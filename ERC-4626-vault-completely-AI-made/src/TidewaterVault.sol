// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IStrategy} from "./interfaces/IStrategy.sol";

/// @title TidewaterVault
/// @author Tidewater Finance (hypothetical)
/// @notice ERC-4626 tokenized yield vault. Users deposit an underlying asset (e.g. USDC) and receive
///         vault shares. A keeper allocates idle assets to a single pluggable yield strategy; the
///         protocol takes a performance fee on yield, paid by minting shares to the fee recipient.
///
/// @dev ERC-4626 implementation notes:
///  - Share price = (totalAssets + 1) / (totalSupply + 10**decimalsOffset). The virtual shares/assets
///    make first-depositor ("inflation") attacks unprofitable. Shares have 18 decimals for any asset
///    with <= 18 decimals.
///  - Performance fees accrue on every user interaction. All view functions (convert*, preview*, max*)
///    simulate that accrual, so previews are exact for an action executed in the same block.
///  - There are no entry/exit fees, so convertToX and previewX agree except for rounding direction.
///  - Rounding always favors the vault: deposit/redeem round shares/assets down, mint/withdraw round up.
///  - maxDeposit/maxMint honor the deposit cap and pause state. maxWithdraw/maxRedeem honor the owner's
///    balance, pause state and the liquidity that can actually be pulled from the strategy right now.
///  - Fee-on-transfer and rebasing underlying tokens are NOT supported.
contract TidewaterVault is
    ERC20,
    IERC4626,
    Ownable2Step,
    Pausable,
    ReentrancyGuard
{
    using SafeERC20 for IERC20;
    using Math for uint256;

    /*//////////////////////////////////////////////////////////////
                                CONSTANTS
    //////////////////////////////////////////////////////////////*/

    /// @notice Basis-point denominator.
    uint256 public constant BPS = 10_000;

    /// @notice Hard ceiling on the performance fee (20%).
    uint256 public constant MAX_PERFORMANCE_FEE = 2_000;

    /*//////////////////////////////////////////////////////////////
                               IMMUTABLES
    //////////////////////////////////////////////////////////////*/

    IERC20 private immutable _asset;
    uint8 private immutable _underlyingDecimals;
    uint8 private immutable _decimalsOffset;

    /*//////////////////////////////////////////////////////////////
                                 STORAGE
    //////////////////////////////////////////////////////////////*/

    /// @notice Strategy idle assets are allocated to. address(0) means none.
    IStrategy public strategy;

    /// @notice Account allowed to move assets between the vault and the strategy.
    address public keeper;

    /// @notice Account allowed to pause the vault and pull assets out of the strategy in emergencies.
    address public guardian;

    /// @notice Receives performance fee shares.
    address public feeRecipient;

    /// @notice Performance fee, in basis points of yield.
    uint256 public performanceFee;

    /// @notice Maximum totalAssets the vault accepts through deposit/mint. type(uint256).max = uncapped.
    uint256 public depositCap;

    /// @notice totalAssets as of the last fee accrual, adjusted for deposits and withdrawals since.
    uint256 public lastTotalAssets;

    /*//////////////////////////////////////////////////////////////
                                 EVENTS
    //////////////////////////////////////////////////////////////*/

    event FeeAccrued(uint256 newTotalAssets, uint256 feeShares);
    event StrategyUpdated(
        address indexed oldStrategy,
        address indexed newStrategy
    );
    event KeeperUpdated(address indexed keeper);
    event GuardianUpdated(address indexed guardian);
    event FeeRecipientUpdated(address indexed feeRecipient);
    event PerformanceFeeUpdated(uint256 performanceFee);
    event DepositCapUpdated(uint256 depositCap);
    event Allocated(uint256 assets);
    event Deallocated(uint256 assets);

    /*//////////////////////////////////////////////////////////////
                                 ERRORS
    //////////////////////////////////////////////////////////////*/

    error ERC4626ExceededMaxDeposit(
        address receiver,
        uint256 assets,
        uint256 max
    );
    error ERC4626ExceededMaxMint(address receiver, uint256 shares, uint256 max);
    error ERC4626ExceededMaxWithdraw(
        address owner,
        uint256 assets,
        uint256 max
    );
    error ERC4626ExceededMaxRedeem(address owner, uint256 shares, uint256 max);

    error Unauthorized();
    error ZeroAddress();
    error FeeTooHigh();
    error FeeRecipientNotSet();
    error NoStrategy();
    error StrategyNotEmpty();
    error StrategyMismatch();
    error InsufficientLiquidity();

    /*//////////////////////////////////////////////////////////////
                                MODIFIERS
    //////////////////////////////////////////////////////////////*/

    modifier onlyKeeper() {
        if (msg.sender != keeper && msg.sender != owner())
            revert Unauthorized();
        _;
    }

    modifier onlyGuardian() {
        if (msg.sender != guardian && msg.sender != owner())
            revert Unauthorized();
        _;
    }

    modifier onlyKeeperOrGuardian() {
        if (
            msg.sender != keeper &&
            msg.sender != guardian &&
            msg.sender != owner()
        ) revert Unauthorized();
        _;
    }

    /*//////////////////////////////////////////////////////////////
                               CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor(
        IERC20 asset_,
        string memory name_,
        string memory symbol_,
        address owner_,
        address feeRecipient_,
        uint256 performanceFee_,
        uint256 depositCap_
    ) ERC20(name_, symbol_) Ownable(owner_) {
        if (address(asset_) == address(0)) revert ZeroAddress();
        if (performanceFee_ > MAX_PERFORMANCE_FEE) revert FeeTooHigh();
        if (performanceFee_ != 0 && feeRecipient_ == address(0))
            revert FeeRecipientNotSet();

        (bool success, uint8 assetDecimals) = _tryGetAssetDecimals(asset_);
        uint8 underlyingDecimals = success ? assetDecimals : 18;

        _asset = asset_;
        _underlyingDecimals = underlyingDecimals;
        _decimalsOffset = underlyingDecimals < 18 ? 18 - underlyingDecimals : 0;

        feeRecipient = feeRecipient_;
        performanceFee = performanceFee_;
        depositCap = depositCap_;

        emit FeeRecipientUpdated(feeRecipient_);
        emit PerformanceFeeUpdated(performanceFee_);
        emit DepositCapUpdated(depositCap_);
    }

    /*//////////////////////////////////////////////////////////////
                            ERC20 METADATA
    //////////////////////////////////////////////////////////////*/

    /// @notice Share decimals: underlying decimals + offset (18 for any asset with <= 18 decimals).
    function decimals()
        public
        view
        override(IERC20Metadata, ERC20)
        returns (uint8)
    {
        return _underlyingDecimals + _decimalsOffset;
    }

    /*//////////////////////////////////////////////////////////////
                          ERC4626 ACCOUNTING
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IERC4626
    function asset() public view returns (address) {
        return address(_asset);
    }

    /// @inheritdoc IERC4626
    /// @dev Idle balance + everything held by the strategy (including accrued, unrealized yield).
    function totalAssets() public view returns (uint256) {
        uint256 idle = _asset.balanceOf(address(this));
        IStrategy s = strategy;
        return address(s) == address(0) ? idle : idle + s.totalAssets();
    }

    /// @inheritdoc IERC4626
    function convertToShares(uint256 assets) public view returns (uint256) {
        (uint256 feeShares, uint256 newTotalAssets) = _accruedFeeShares();
        return
            _convertToSharesWithTotals(
                assets,
                totalSupply() + feeShares,
                newTotalAssets,
                Math.Rounding.Floor
            );
    }

    /// @inheritdoc IERC4626
    function convertToAssets(uint256 shares) public view returns (uint256) {
        (uint256 feeShares, uint256 newTotalAssets) = _accruedFeeShares();
        return
            _convertToAssetsWithTotals(
                shares,
                totalSupply() + feeShares,
                newTotalAssets,
                Math.Rounding.Floor
            );
    }

    /*//////////////////////////////////////////////////////////////
                            ERC4626 LIMITS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IERC4626
    function maxDeposit(address) public view returns (uint256) {
        if (paused()) return 0;
        return _remainingCap(totalAssets());
    }

    /// @inheritdoc IERC4626
    function maxMint(address) public view returns (uint256) {
        if (paused()) return 0;
        (uint256 feeShares, uint256 newTotalAssets) = _accruedFeeShares();
        return _maxMint(totalSupply() + feeShares, newTotalAssets);
    }

    /// @inheritdoc IERC4626
    function maxWithdraw(address owner_) public view returns (uint256) {
        if (paused()) return 0;
        (uint256 feeShares, uint256 newTotalAssets) = _accruedFeeShares();
        return _maxWithdraw(owner_, totalSupply() + feeShares, newTotalAssets);
    }

    /// @inheritdoc IERC4626
    function maxRedeem(address owner_) public view returns (uint256) {
        if (paused()) return 0;
        (uint256 feeShares, uint256 newTotalAssets) = _accruedFeeShares();
        return _maxRedeem(owner_, totalSupply() + feeShares, newTotalAssets);
    }

    /*//////////////////////////////////////////////////////////////
                           ERC4626 PREVIEWS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IERC4626
    function previewDeposit(uint256 assets) public view returns (uint256) {
        (uint256 feeShares, uint256 newTotalAssets) = _accruedFeeShares();
        return
            _convertToSharesWithTotals(
                assets,
                totalSupply() + feeShares,
                newTotalAssets,
                Math.Rounding.Floor
            );
    }

    /// @inheritdoc IERC4626
    function previewMint(uint256 shares) public view returns (uint256) {
        (uint256 feeShares, uint256 newTotalAssets) = _accruedFeeShares();
        return
            _convertToAssetsWithTotals(
                shares,
                totalSupply() + feeShares,
                newTotalAssets,
                Math.Rounding.Ceil
            );
    }

    /// @inheritdoc IERC4626
    function previewWithdraw(uint256 assets) public view returns (uint256) {
        (uint256 feeShares, uint256 newTotalAssets) = _accruedFeeShares();
        return
            _convertToSharesWithTotals(
                assets,
                totalSupply() + feeShares,
                newTotalAssets,
                Math.Rounding.Ceil
            );
    }

    /// @inheritdoc IERC4626
    function previewRedeem(uint256 shares) public view returns (uint256) {
        (uint256 feeShares, uint256 newTotalAssets) = _accruedFeeShares();
        return
            _convertToAssetsWithTotals(
                shares,
                totalSupply() + feeShares,
                newTotalAssets,
                Math.Rounding.Floor
            );
    }

    /*//////////////////////////////////////////////////////////////
                          ERC4626 USER ACTIONS
    //////////////////////////////////////////////////////////////*/

    /// @inheritdoc IERC4626
    function deposit(
        uint256 assets,
        address receiver
    ) external nonReentrant whenNotPaused returns (uint256 shares) {
        uint256 newTotalAssets = _accrueFee();

        uint256 maxAssets = _remainingCap(newTotalAssets);
        if (assets > maxAssets)
            revert ERC4626ExceededMaxDeposit(receiver, assets, maxAssets);

        shares = _convertToSharesWithTotals(
            assets,
            totalSupply(),
            newTotalAssets,
            Math.Rounding.Floor
        );
        _deposit(msg.sender, receiver, assets, shares);
    }

    /// @inheritdoc IERC4626
    function mint(
        uint256 shares,
        address receiver
    ) external nonReentrant whenNotPaused returns (uint256 assets) {
        uint256 newTotalAssets = _accrueFee();
        uint256 supply = totalSupply();

        uint256 maxShares = _maxMint(supply, newTotalAssets);
        if (shares > maxShares)
            revert ERC4626ExceededMaxMint(receiver, shares, maxShares);

        assets = _convertToAssetsWithTotals(
            shares,
            supply,
            newTotalAssets,
            Math.Rounding.Ceil
        );
        _deposit(msg.sender, receiver, assets, shares);
    }

    /// @inheritdoc IERC4626
    function withdraw(
        uint256 assets,
        address receiver,
        address owner_
    ) external nonReentrant whenNotPaused returns (uint256 shares) {
        uint256 newTotalAssets = _accrueFee();
        uint256 supply = totalSupply();

        uint256 maxAssets = _maxWithdraw(owner_, supply, newTotalAssets);
        if (assets > maxAssets)
            revert ERC4626ExceededMaxWithdraw(owner_, assets, maxAssets);

        shares = _convertToSharesWithTotals(
            assets,
            supply,
            newTotalAssets,
            Math.Rounding.Ceil
        );
        _withdraw(msg.sender, receiver, owner_, assets, shares);
    }

    /// @inheritdoc IERC4626
    function redeem(
        uint256 shares,
        address receiver,
        address owner_
    ) external nonReentrant whenNotPaused returns (uint256 assets) {
        uint256 newTotalAssets = _accrueFee();
        uint256 supply = totalSupply();

        uint256 maxShares = _maxRedeem(owner_, supply, newTotalAssets);
        if (shares > maxShares)
            revert ERC4626ExceededMaxRedeem(owner_, shares, maxShares);

        assets = _convertToAssetsWithTotals(
            shares,
            supply,
            newTotalAssets,
            Math.Rounding.Floor
        );
        _withdraw(msg.sender, receiver, owner_, assets, shares);
    }

    /*//////////////////////////////////////////////////////////////
                           KEEPER / GUARDIAN
    //////////////////////////////////////////////////////////////*/

    /// @notice Accrues the performance fee. Callable by anyone.
    function accrueFee() external nonReentrant {
        _accrueFee();
    }

    /// @notice Moves `assets` of idle underlying into the strategy.
    function allocate(
        uint256 assets
    ) external nonReentrant whenNotPaused onlyKeeper {
        IStrategy s = strategy;
        if (address(s) == address(0)) revert NoStrategy();

        _accrueFee();
        _asset.forceApprove(address(s), assets);
        s.deposit(assets);
        _syncTotalAssets();

        emit Allocated(assets);
    }

    /// @notice Pulls `assets` of underlying out of the strategy back to the vault.
    /// @param assets Amount to pull; type(uint256).max pulls everything currently withdrawable.
    function deallocate(
        uint256 assets
    ) external nonReentrant onlyKeeperOrGuardian {
        IStrategy s = strategy;
        if (address(s) == address(0)) revert NoStrategy();

        _accrueFee();
        if (assets == type(uint256).max) assets = s.maxWithdraw();
        s.withdraw(assets, address(this));
        _syncTotalAssets();

        emit Deallocated(assets);
    }

    /// @notice Pauses deposits, mints, withdrawals, redemptions and allocations.
    function pause() external onlyGuardian {
        _pause();
    }

    /// @notice Unpauses the vault.
    function unpause() external onlyOwner {
        _unpause();
    }

    /*//////////////////////////////////////////////////////////////
                                 ADMIN
    //////////////////////////////////////////////////////////////*/

    /// @notice Replaces the strategy. The current strategy must be fully deallocated first.
    /// @param newStrategy The new strategy, or address(0) to detach.
    function setStrategy(
        IStrategy newStrategy
    ) external nonReentrant onlyOwner {
        IStrategy oldStrategy = strategy;
        if (
            address(oldStrategy) != address(0) && oldStrategy.totalAssets() != 0
        ) revert StrategyNotEmpty();
        if (address(newStrategy) != address(0)) {
            if (
                newStrategy.asset() != address(_asset) ||
                newStrategy.vault() != address(this)
            ) {
                revert StrategyMismatch();
            }
        }

        _accrueFee();
        strategy = newStrategy;
        // Anything the new strategy already holds is not yield earned by the vault, so don't charge fees on it.
        _syncTotalAssets();

        emit StrategyUpdated(address(oldStrategy), address(newStrategy));
    }

    function setPerformanceFee(uint256 newFee) external nonReentrant onlyOwner {
        if (newFee > MAX_PERFORMANCE_FEE) revert FeeTooHigh();
        if (newFee != 0 && feeRecipient == address(0))
            revert FeeRecipientNotSet();

        // Settle yield earned so far under the old fee.
        _accrueFee();
        performanceFee = newFee;

        emit PerformanceFeeUpdated(newFee);
    }

    function setFeeRecipient(
        address newFeeRecipient
    ) external nonReentrant onlyOwner {
        if (newFeeRecipient == address(0) && performanceFee != 0)
            revert FeeRecipientNotSet();

        // Pay fees owed so far to the old recipient.
        _accrueFee();
        feeRecipient = newFeeRecipient;

        emit FeeRecipientUpdated(newFeeRecipient);
    }

    function setDepositCap(uint256 newCap) external onlyOwner {
        depositCap = newCap;
        emit DepositCapUpdated(newCap);
    }

    function setKeeper(address newKeeper) external onlyOwner {
        keeper = newKeeper;
        emit KeeperUpdated(newKeeper);
    }

    function setGuardian(address newGuardian) external onlyOwner {
        guardian = newGuardian;
        emit GuardianUpdated(newGuardian);
    }

    /*//////////////////////////////////////////////////////////////
                           INTERNAL: ACTIONS
    //////////////////////////////////////////////////////////////*/

    /// @dev Expects `_accrueFee` to have been called in the same transaction.
    function _deposit(
        address caller,
        address receiver,
        uint256 assets,
        uint256 shares
    ) internal {
        _asset.safeTransferFrom(caller, address(this), assets);
        _mint(receiver, shares);

        lastTotalAssets += assets;

        emit Deposit(caller, receiver, assets, shares);
    }

    /// @dev Expects `_accrueFee` to have been called in the same transaction and `assets` to be within the
    ///      liquidity limit computed by `_maxWithdraw` / `_maxRedeem`.
    function _withdraw(
        address caller,
        address receiver,
        address owner_,
        uint256 assets,
        uint256 shares
    ) internal {
        if (caller != owner_) _spendAllowance(owner_, caller, shares);
        _burn(owner_, shares);

        uint256 last = lastTotalAssets;
        lastTotalAssets = last > assets ? last - assets : 0;

        _ensureIdle(assets);
        _asset.safeTransfer(receiver, assets);

        emit Withdraw(caller, receiver, owner_, assets, shares);
    }

    /// @dev Makes sure at least `assets` underlying sit idle in the vault, pulling the shortfall from the strategy.
    function _ensureIdle(uint256 assets) internal {
        uint256 idle = _asset.balanceOf(address(this));
        if (idle >= assets) return;

        IStrategy s = strategy;
        if (address(s) == address(0)) revert InsufficientLiquidity();

        s.withdraw(assets - idle, address(this));
        if (_asset.balanceOf(address(this)) < assets)
            revert InsufficientLiquidity();
    }

    /*//////////////////////////////////////////////////////////////
                          INTERNAL: FEE LOGIC
    //////////////////////////////////////////////////////////////*/

    /// @dev Mints the accrued fee shares and checkpoints totalAssets.
    /// @return newTotalAssets The vault's current totalAssets.
    function _accrueFee() internal returns (uint256 newTotalAssets) {
        uint256 feeShares;
        (feeShares, newTotalAssets) = _accruedFeeShares();

        if (feeShares != 0) _mint(feeRecipient, feeShares);
        lastTotalAssets = newTotalAssets;

        emit FeeAccrued(newTotalAssets, feeShares);
    }

    /// @dev Fee shares owed on yield since the last checkpoint, and the current totalAssets.
    ///      The fee is `performanceFee` of the yield, paid by minting shares worth exactly that many assets
    ///      at the post-fee share price (rounded down, in favor of depositors).
    function _accruedFeeShares()
        internal
        view
        returns (uint256 feeShares, uint256 newTotalAssets)
    {
        newTotalAssets = totalAssets();

        uint256 fee = performanceFee;
        uint256 last = lastTotalAssets;
        if (fee == 0 || newTotalAssets <= last) return (0, newTotalAssets);

        uint256 supply = totalSupply();
        uint256 feeAssets = (newTotalAssets - last).mulDiv(fee, BPS);
        feeShares = _convertToSharesWithTotals(
            feeAssets,
            supply,
            newTotalAssets - feeAssets,
            Math.Rounding.Floor
        );

        // Unreachable for real tokens (needs ~1e77 shares), but guarantees that `totalSupply + feeShares` and
        // the virtual-share offset stay representable, so no view (incl. max*) can overflow-revert.
        uint256 maxSupply = type(uint256).max - 10 ** _decimalsOffset;
        uint256 room = supply < maxSupply ? maxSupply - supply : 0;
        if (feeShares > room) feeShares = room;
    }

    /// @dev Resets the fee checkpoint to the current totalAssets, so that changes not caused by yield
    ///      (strategy rounding on allocation, a new strategy's pre-existing balance) are not charged a fee.
    function _syncTotalAssets() internal {
        lastTotalAssets = totalAssets();
    }

    /*//////////////////////////////////////////////////////////////
                         INTERNAL: LIMIT LOGIC
    //////////////////////////////////////////////////////////////*/

    function _remainingCap(
        uint256 totalAssets_
    ) internal view returns (uint256) {
        uint256 cap = depositCap;
        if (cap == type(uint256).max) return type(uint256).max;
        return cap > totalAssets_ ? cap - totalAssets_ : 0;
    }

    function _maxMint(
        uint256 newTotalSupply,
        uint256 newTotalAssets
    ) internal view returns (uint256) {
        uint256 remaining = _remainingCap(newTotalAssets);
        if (remaining == type(uint256).max) return type(uint256).max;
        // Rounding down guarantees previewMint(maxMint) <= remaining cap.
        return
            _convertToSharesWithTotals(
                remaining,
                newTotalSupply,
                newTotalAssets,
                Math.Rounding.Floor
            );
    }

    function _maxWithdraw(
        address owner_,
        uint256 newTotalSupply,
        uint256 newTotalAssets
    ) internal view returns (uint256) {
        uint256 ownerAssets = _convertToAssetsWithTotals(
            balanceOf(owner_),
            newTotalSupply,
            newTotalAssets,
            Math.Rounding.Floor
        );
        return Math.min(ownerAssets, _availableLiquidity());
    }

    function _maxRedeem(
        address owner_,
        uint256 newTotalSupply,
        uint256 newTotalAssets
    ) internal view returns (uint256) {
        // Rounding down guarantees previewRedeem(result) <= available liquidity.
        uint256 liquidityShares = _convertToSharesWithTotals(
            _availableLiquidity(),
            newTotalSupply,
            newTotalAssets,
            Math.Rounding.Floor
        );
        return Math.min(balanceOf(owner_), liquidityShares);
    }

    /// @dev Underlying that can be delivered to users right now: idle + what the strategy can return.
    ///      A failing strategy is treated as fully illiquid so that max* functions never revert.
    function _availableLiquidity() internal view returns (uint256 liquidity) {
        liquidity = _asset.balanceOf(address(this));
        IStrategy s = strategy;
        if (address(s) != address(0)) {
            try s.maxWithdraw() returns (uint256 strategyLiquidity) {
                liquidity += strategyLiquidity;
            } catch {}
        }
    }

    /*//////////////////////////////////////////////////////////////
                        INTERNAL: CONVERSIONS
    //////////////////////////////////////////////////////////////*/

    function _convertToSharesWithTotals(
        uint256 assets,
        uint256 newTotalSupply,
        uint256 newTotalAssets,
        Math.Rounding rounding
    ) internal view returns (uint256) {
        return
            assets.mulDiv(
                newTotalSupply + 10 ** _decimalsOffset,
                newTotalAssets + 1,
                rounding
            );
    }

    function _convertToAssetsWithTotals(
        uint256 shares,
        uint256 newTotalSupply,
        uint256 newTotalAssets,
        Math.Rounding rounding
    ) internal view returns (uint256) {
        return
            shares.mulDiv(
                newTotalAssets + 1,
                newTotalSupply + 10 ** _decimalsOffset,
                rounding
            );
    }

    function _tryGetAssetDecimals(
        IERC20 asset_
    ) private view returns (bool, uint8) {
        (bool success, bytes memory data) = address(asset_).staticcall(
            abi.encodeCall(IERC20Metadata.decimals, ())
        );
        if (success && data.length >= 32) {
            uint256 returned = abi.decode(data, (uint256));
            // casting to 'uint8' is safe because the value was range-checked on the same line
            // forge-lint: disable-next-line(unsafe-typecast)
            if (returned <= type(uint8).max) return (true, uint8(returned));
        }
        return (false, 0);
    }
}
