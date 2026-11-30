// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

// Reference vaults used to validate the kit itself. Each "Bad*" vault carries exactly
// one deliberate bug; report/selftest.py asserts the suite flags exactly the expected IDs.

import {ERC20 as SolERC20} from "solmate/tokens/ERC20.sol";
import {ERC4626 as SolERC4626} from "solmate/tokens/ERC4626.sol";
import {FixedPointMathLib} from "solmate/utils/FixedPointMathLib.sol";
import {ERC20 as OZERC20, IERC20 as OZIERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC4626 as OZERC4626} from "@openzeppelin/contracts/token/ERC20/extensions/ERC4626.sol";
import {Math as OZMath} from "@openzeppelin/contracts/utils/math/Math.sol";

contract MockToken is SolERC20 {
    constructor() SolERC20("Mock", "MOCK", 18) {}
}

/// @notice Known-good: OpenZeppelin ERC4626 with a decimals offset (virtual shares).
contract GoodVault is OZERC4626 {
    constructor(address asset_) OZERC20("Good Vault", "gV") OZERC4626(OZIERC20(asset_)) {}

    function _decimalsOffset() internal pure override returns (uint8) {
        return 6;
    }
}

/// @notice LOW (E09 only): maxRedeem is capped by liquidity converted to shares with the virtual asset (+1),
///         rounded down. After a loss the cap lands just below the last holder's balance, so
///         redeem(balanceOf) reverts while redeem(maxRedeem) exits with dust left. Pattern seen in a
///         custom vault in the wild; no value is at risk, so E03 (stuck value) must NOT fire.
contract LiquidityCappedMaxRedeemVault is GoodVault {
    constructor(address asset_) GoodVault(asset_) {}

    function maxRedeem(address owner) public view override returns (uint256) {
        uint256 liquidityShares = _convertToShares(totalAssets(), OZMath.Rounding.Floor);
        uint256 bal = balanceOf(owner);
        return bal < liquidityShares ? bal : liquidityShares;
    }
}

/// @notice Vanilla solmate vault: compliant, but no first-depositor protection.
contract SolmateVault is SolERC4626 {
    constructor(address asset_) SolERC4626(SolERC20(asset_), "Solmate Vault", "sV") {}

    function totalAssets() public view virtual override returns (uint256) {
        return asset.balanceOf(address(this));
    }
}

/// @notice BUG: previewWithdraw (used by withdraw) rounds DOWN, burning too few shares.
contract BadWithdrawRoundingVault is SolmateVault {
    using FixedPointMathLib for uint256;

    constructor(address asset_) SolmateVault(asset_) {}

    function previewWithdraw(uint256 assets) public view override returns (uint256) {
        uint256 supply = totalSupply;
        return supply == 0 ? assets : assets.mulDivDown(supply, totalAssets());
    }
}

/// @notice BUG: enforces a deposit cap, but maxDeposit/maxMint still report type(uint256).max.
contract BadMaxDepositVault is SolmateVault {
    uint256 public constant CAP = 1_000_000e18;

    constructor(address asset_) SolmateVault(asset_) {}

    function afterDeposit(uint256, uint256) internal view override {
        require(totalAssets() <= CAP, "CAP");
    }
}

/// @notice BUG: withdraw/redeem never check or spend the owner's share allowance.
contract BadAllowanceVault is SolmateVault {
    constructor(address asset_) SolmateVault(asset_) {}

    function withdraw(uint256 assets, address receiver, address owner) public override returns (uint256 shares) {
        shares = previewWithdraw(assets);
        _burn(owner, shares);
        emit Withdraw(msg.sender, receiver, owner, assets, shares);
        asset.transfer(receiver, assets);
    }

    function redeem(uint256 shares, address receiver, address owner) public override returns (uint256 assets) {
        require((assets = previewRedeem(shares)) != 0, "ZERO_ASSETS");
        _burn(owner, shares);
        emit Withdraw(msg.sender, receiver, owner, assets, shares);
        asset.transfer(receiver, assets);
    }
}

/// @notice BUG: deposit takes a 1% fee in shares, but previewDeposit ignores the fee.
contract BadFeePreviewVault is SolmateVault {
    constructor(address asset_) SolmateVault(asset_) {}

    function deposit(uint256 assets, address receiver) public override returns (uint256 shares) {
        shares = previewDeposit(assets) * 99 / 100;
        require(shares != 0, "ZERO_SHARES");
        asset.transferFrom(msg.sender, address(this), assets);
        _mint(receiver, shares);
        emit Deposit(msg.sender, receiver, assets, shares);
    }
}

/// @notice BUG: maxDeposit depends on the owner's asset balance (spec: MUST NOT rely on balanceOf of asset).
contract BadMaxDependsOnBalanceVault is SolmateVault {
    constructor(address asset_) SolmateVault(asset_) {}

    function maxDeposit(address owner) public view override returns (uint256) {
        return type(uint256).max - asset.balanceOf(owner);
    }
}

/// @notice BUG: deposit emits Deposit with sender and owner swapped.
contract BadEventVault is SolmateVault {
    constructor(address asset_) SolmateVault(asset_) {}

    function deposit(uint256 assets, address receiver) public override returns (uint256 shares) {
        require((shares = previewDeposit(assets)) != 0, "ZERO_SHARES");
        asset.transferFrom(msg.sender, address(this), assets);
        _mint(receiver, shares);
        emit Deposit(receiver, msg.sender, assets, shares);
    }
}

/// @notice BUG (stateful-only): a 20%/yr management fee accrues as shares on every action, but the
///         view functions (preview*, max*, convert*) ignore the pending accrual. Right after any
///         action they are exact, so phase 1 passes; after time passes, previewWithdraw/previewRedeem
///         and maxWithdraw are stale in the user's favour.
contract BadFeeAccrualVault is SolmateVault {
    address public constant FEE_TO = address(0xFEE);
    uint256 public constant RATE = 0.2e18;
    uint256 public lastAccrual;

    constructor(address asset_) SolmateVault(asset_) {
        lastAccrual = block.timestamp;
    }

    function _accrue() internal {
        uint256 dt = block.timestamp - lastAccrual;
        lastAccrual = block.timestamp;
        uint256 supply = totalSupply;
        if (dt == 0 || supply == 0) return;
        uint256 fee = supply * RATE * dt / (365 days * 1e18);
        if (fee > 0) _mint(FEE_TO, fee);
    }

    function deposit(uint256 assets, address receiver) public override returns (uint256) {
        _accrue();
        return super.deposit(assets, receiver);
    }

    function mint(uint256 shares, address receiver) public override returns (uint256) {
        _accrue();
        return super.mint(shares, receiver);
    }

    function withdraw(uint256 assets, address receiver, address owner) public override returns (uint256) {
        _accrue();
        return super.withdraw(assets, receiver, owner);
    }

    function redeem(uint256 shares, address receiver, address owner) public override returns (uint256) {
        _accrue();
        return super.redeem(shares, receiver, owner);
    }
}

/// @notice BUG (phase 3): internal accounting adds deposits but forgets to subtract withdrawals,
///         so totalAssets() is overstated after any exit. Every view agrees with every action
///         (so most compliance checks pass), but claims exceed holdings: the last users can't exit.
contract BadInsolventVault is SolmateVault {
    uint256 public stored;

    constructor(address asset_) SolmateVault(asset_) {}

    function totalAssets() public view override returns (uint256) {
        return stored;
    }

    function afterDeposit(uint256 assets, uint256) internal override {
        stored += assets;
    }
    // missing: beforeWithdraw(assets, shares) { stored -= assets; }
}

/// @notice BUG (phase 3): share transfers mint a 1% "loyalty reward" to the recipient, silently
///         diluting every other holder. ERC4626 compliance checks never transfer shares.
contract BadTransferMintVault is SolmateVault {
    constructor(address asset_) SolmateVault(asset_) {}

    function transfer(address to, uint256 amount) public override returns (bool) {
        super.transfer(to, amount);
        _mint(to, amount / 100);
        return true;
    }
}
