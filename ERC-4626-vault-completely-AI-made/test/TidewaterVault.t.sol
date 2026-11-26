// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

import {TidewaterVault} from "../src/TidewaterVault.sol";
import {LendingPoolStrategy} from "../src/strategies/LendingPoolStrategy.sol";
import {IStrategy} from "../src/interfaces/IStrategy.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockLendingPool} from "./mocks/MockLendingPool.sol";

contract TidewaterVaultTest is Test {
    uint256 internal constant ONE_USDC = 1e6;
    uint256 internal constant FEE = 1_000; // 10%

    address internal owner = makeAddr("owner");
    address internal keeper = makeAddr("keeper");
    address internal guardian = makeAddr("guardian");
    address internal treasury = makeAddr("treasury");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal borrower = makeAddr("borrower");

    MockERC20 internal usdc;
    MockLendingPool internal pool;
    LendingPoolStrategy internal strategy;
    TidewaterVault internal vault;

    function setUp() public {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        pool = new MockLendingPool();
        pool.setApr(address(usdc), 1_000); // 10% APR

        vault = new TidewaterVault(
            IERC20(address(usdc)), "Tidewater USDC", "twUSDC", owner, treasury, FEE, type(uint256).max
        );
        strategy = new LendingPoolStrategy(address(usdc), address(vault), pool);

        vm.startPrank(owner);
        vault.setStrategy(strategy);
        vault.setKeeper(keeper);
        vault.setGuardian(guardian);
        vm.stopPrank();

        _fund(alice, 1_000_000 * ONE_USDC);
        _fund(bob, 1_000_000 * ONE_USDC);
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/

    function _fund(address who, uint256 amount) internal {
        usdc.mint(who, amount);
        vm.prank(who);
        usdc.approve(address(vault), type(uint256).max);
    }

    function _deposit(address who, uint256 assets) internal returns (uint256) {
        vm.prank(who);
        return vault.deposit(assets, who);
    }

    /// @dev Moves time forward and makes the pool solvent for the interest that accrued.
    function _accrueInterest(uint256 elapsed) internal {
        uint256 before = pool.balanceOf(address(usdc), address(strategy));
        skip(elapsed);
        uint256 interest = pool.balanceOf(address(usdc), address(strategy)) - before;
        usdc.mint(address(pool), interest); // borrowers repay
    }

    /*//////////////////////////////////////////////////////////////
                                METADATA
    //////////////////////////////////////////////////////////////*/

    function test_metadata() public view {
        assertEq(vault.asset(), address(usdc));
        assertEq(vault.decimals(), 18);
        assertEq(vault.name(), "Tidewater USDC");
        assertEq(vault.symbol(), "twUSDC");
        assertEq(vault.totalAssets(), 0);
    }

    function test_decimals_18DecimalAsset() public {
        MockERC20 dai = new MockERC20("Dai", "DAI", 18);
        TidewaterVault v = new TidewaterVault(IERC20(address(dai)), "x", "x", owner, treasury, 0, type(uint256).max);
        assertEq(v.decimals(), 18);
        assertEq(v.convertToShares(1e18), 1e18);
    }

    /*//////////////////////////////////////////////////////////////
                          DEPOSIT / MINT / EVENTS
    //////////////////////////////////////////////////////////////*/

    function test_deposit_mintsSharesAndEmits() public {
        uint256 assets = 1_000 * ONE_USDC;
        uint256 expected = vault.previewDeposit(assets);

        vm.expectEmit(true, true, false, true, address(vault));
        emit IERC4626.Deposit(alice, bob, assets, expected);
        vm.prank(alice);
        uint256 shares = vault.deposit(assets, bob);

        assertEq(shares, expected);
        assertEq(shares, assets * 1e12); // 1:1 at 18-decimal share precision
        assertEq(vault.balanceOf(bob), shares);
        assertEq(vault.totalAssets(), assets);
        assertEq(usdc.balanceOf(address(vault)), assets);
    }

    function test_mint_pullsPreviewedAssets() public {
        uint256 shares = 500e18;
        uint256 expected = vault.previewMint(shares);

        vm.expectEmit(true, true, false, true, address(vault));
        emit IERC4626.Deposit(alice, alice, expected, shares);
        vm.prank(alice);
        uint256 assets = vault.mint(shares, alice);

        assertEq(assets, expected);
        assertEq(assets, 500 * ONE_USDC);
        assertEq(vault.balanceOf(alice), shares);
    }

    /*//////////////////////////////////////////////////////////////
                         WITHDRAW / REDEEM / ALLOWANCE
    //////////////////////////////////////////////////////////////*/

    function test_withdraw_byOwner() public {
        _deposit(alice, 1_000 * ONE_USDC);
        uint256 expectedShares = vault.previewWithdraw(400 * ONE_USDC);

        vm.expectEmit(true, true, true, true, address(vault));
        emit IERC4626.Withdraw(alice, bob, alice, 400 * ONE_USDC, expectedShares);
        vm.prank(alice);
        uint256 shares = vault.withdraw(400 * ONE_USDC, bob, alice);

        assertEq(shares, expectedShares);
        assertEq(usdc.balanceOf(bob), 1_000_400 * ONE_USDC);
        assertEq(vault.totalAssets(), 600 * ONE_USDC);
    }

    function test_redeem_byApprovedSpender_spendsAllowance() public {
        uint256 shares = _deposit(alice, 1_000 * ONE_USDC);
        vm.prank(alice);
        vault.approve(bob, shares);

        vm.prank(bob);
        uint256 assets = vault.redeem(shares, bob, alice);

        assertEq(assets, 1_000 * ONE_USDC);
        assertEq(vault.allowance(alice, bob), 0);
        assertEq(vault.balanceOf(alice), 0);
    }

    function test_withdraw_withoutAllowance_reverts() public {
        _deposit(alice, 1_000 * ONE_USDC);
        vm.prank(bob);
        vm.expectRevert();
        vault.withdraw(1, bob, alice);
    }

    function test_withdraw_moreThanBalance_reverts() public {
        _deposit(alice, 1_000 * ONE_USDC);
        uint256 max = vault.maxWithdraw(alice);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(TidewaterVault.ERC4626ExceededMaxWithdraw.selector, alice, max + 1, max)
        );
        vault.withdraw(max + 1, alice, alice);
    }

    /*//////////////////////////////////////////////////////////////
                               DEPOSIT CAP
    //////////////////////////////////////////////////////////////*/

    function test_depositCap_limitsMaxDepositAndMint() public {
        vm.prank(owner);
        vault.setDepositCap(1_000 * ONE_USDC);
        _deposit(alice, 600 * ONE_USDC);

        assertEq(vault.maxDeposit(bob), 400 * ONE_USDC);
        assertEq(vault.maxMint(bob), vault.convertToShares(400 * ONE_USDC));

        vm.prank(bob);
        vm.expectRevert(
            abi.encodeWithSelector(
                TidewaterVault.ERC4626ExceededMaxDeposit.selector, bob, 400 * ONE_USDC + 1, 400 * ONE_USDC
            )
        );
        vault.deposit(400 * ONE_USDC + 1, bob);

        // Minting exactly maxMint must succeed and stay within the cap.
        uint256 maxShares = vault.maxMint(bob);
        vm.prank(bob);
        vault.mint(maxShares, bob);
        assertLe(vault.totalAssets(), 1_000 * ONE_USDC);
        assertEq(vault.maxDeposit(bob), 0);
    }

    /*//////////////////////////////////////////////////////////////
                                 PAUSE
    //////////////////////////////////////////////////////////////*/

    function test_pause_zeroesLimitsAndBlocksActions() public {
        _deposit(alice, 1_000 * ONE_USDC);
        vm.prank(guardian);
        vault.pause();

        assertEq(vault.maxDeposit(alice), 0);
        assertEq(vault.maxMint(alice), 0);
        assertEq(vault.maxWithdraw(alice), 0);
        assertEq(vault.maxRedeem(alice), 0);

        vm.startPrank(alice);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.deposit(1, alice);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.mint(1, alice);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.withdraw(1, alice, alice);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vault.redeem(1, alice, alice);
        vm.stopPrank();

        // Guardian cannot unpause, owner can.
        vm.prank(guardian);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, guardian));
        vault.unpause();
        vm.prank(owner);
        vault.unpause();
        assertEq(vault.maxWithdraw(alice), 1_000 * ONE_USDC);
    }

    /*//////////////////////////////////////////////////////////////
                         STRATEGY & LIQUIDITY
    //////////////////////////////////////////////////////////////*/

    function test_allocate_keepsTotalAssetsAndWithdrawPullsFromStrategy() public {
        _deposit(alice, 1_000 * ONE_USDC);
        vm.prank(keeper);
        vault.allocate(900 * ONE_USDC);

        assertEq(usdc.balanceOf(address(vault)), 100 * ONE_USDC);
        assertEq(strategy.totalAssets(), 900 * ONE_USDC);
        assertEq(vault.totalAssets(), 1_000 * ONE_USDC);

        // Withdrawal larger than idle pulls the shortfall from the strategy.
        vm.prank(alice);
        vault.withdraw(500 * ONE_USDC, alice, alice);
        assertEq(usdc.balanceOf(address(vault)), 0);
        assertEq(strategy.totalAssets(), 500 * ONE_USDC);
    }

    function test_illiquidStrategy_limitsMaxWithdrawAndRedeem() public {
        _deposit(alice, 1_000 * ONE_USDC);
        vm.prank(keeper);
        vault.allocate(800 * ONE_USDC);

        // Borrowers take 700 of the 800 out of the pool: only 200 idle + 100 pool liquidity is withdrawable.
        pool.simulateBorrow(address(usdc), 700 * ONE_USDC, borrower);

        assertEq(vault.totalAssets(), 1_000 * ONE_USDC);
        assertEq(vault.maxWithdraw(alice), 300 * ONE_USDC);
        assertEq(vault.maxRedeem(alice), vault.convertToShares(300 * ONE_USDC));

        vm.startPrank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                TidewaterVault.ERC4626ExceededMaxWithdraw.selector, alice, 300 * ONE_USDC + 1, 300 * ONE_USDC
            )
        );
        vault.withdraw(300 * ONE_USDC + 1, alice, alice);

        uint256 maxShares = vault.maxRedeem(alice);
        vault.redeem(maxShares, alice, alice);
        vm.stopPrank();
        assertEq(vault.maxWithdraw(alice), 0);
    }

    function test_setStrategy_requiresEmptyStrategy() public {
        _deposit(alice, 1_000 * ONE_USDC);
        vm.prank(keeper);
        vault.allocate(1_000 * ONE_USDC);

        LendingPoolStrategy next = new LendingPoolStrategy(address(usdc), address(vault), pool);
        vm.prank(owner);
        vm.expectRevert(TidewaterVault.StrategyNotEmpty.selector);
        vault.setStrategy(next);

        vm.prank(guardian);
        vault.deallocate(type(uint256).max);
        vm.prank(owner);
        vault.setStrategy(next);
        assertEq(address(vault.strategy()), address(next));
        assertEq(vault.totalAssets(), 1_000 * ONE_USDC);
    }

    function test_setStrategy_rejectsMismatchedStrategy() public {
        MockERC20 other = new MockERC20("Other", "OTH", 6);
        LendingPoolStrategy wrongAsset = new LendingPoolStrategy(address(other), address(vault), pool);
        LendingPoolStrategy wrongVault = new LendingPoolStrategy(address(usdc), address(0xBEEF), pool);

        vm.startPrank(owner);
        vault.deallocate(type(uint256).max); // no-op, strategy is empty
        vm.expectRevert(TidewaterVault.StrategyMismatch.selector);
        vault.setStrategy(wrongAsset);
        vm.expectRevert(TidewaterVault.StrategyMismatch.selector);
        vault.setStrategy(wrongVault);
        vm.stopPrank();
    }

    /*//////////////////////////////////////////////////////////////
                                  FEES
    //////////////////////////////////////////////////////////////*/

    function test_performanceFee_isTenPercentOfYield() public {
        _deposit(alice, 100_000 * ONE_USDC);
        vm.prank(keeper);
        vault.allocate(100_000 * ONE_USDC);

        _accrueInterest(365 days); // 10% APR -> 10_000 USDC yield
        uint256 yield_ = vault.totalAssets() - 100_000 * ONE_USDC;
        assertApproxEqAbs(yield_, 10_000 * ONE_USDC, 1);

        vault.accrueFee();

        uint256 treasuryAssets = vault.convertToAssets(vault.balanceOf(treasury));
        assertApproxEqAbs(treasuryAssets, yield_ / 10, 2);
        assertApproxEqAbs(vault.convertToAssets(vault.balanceOf(alice)), 100_000 * ONE_USDC + yield_ * 9 / 10, 2);
    }

    function test_previews_includePendingFee() public {
        _deposit(alice, 100_000 * ONE_USDC);
        vm.prank(keeper);
        vault.allocate(100_000 * ONE_USDC);
        _accrueInterest(30 days);

        // Previews taken before the fee is minted must match the action that mints it.
        uint256 previewShares = vault.previewDeposit(1_000 * ONE_USDC);
        uint256 previewAssets = vault.previewRedeem(vault.balanceOf(alice));
        uint256 maxW = vault.maxWithdraw(alice);

        assertEq(_deposit(bob, 1_000 * ONE_USDC), previewShares);
        assertGt(vault.balanceOf(treasury), 0);
        assertEq(vault.previewRedeem(vault.balanceOf(alice)), previewAssets);
        assertEq(vault.maxWithdraw(alice), maxW);
    }

    function test_noFeeOnLossRecovery_onlyOnNetNewYield() public {
        _deposit(alice, 1_000 * ONE_USDC);
        // 100 USDC loss (e.g. bad debt), then recovered via a donation.
        usdc.burn(address(vault), 100 * ONE_USDC);
        vault.accrueFee();
        assertEq(vault.balanceOf(treasury), 0);

        usdc.mint(address(vault), 100 * ONE_USDC);
        vault.accrueFee();
        // Documented design choice: no high-water mark, so recovery is treated as yield.
        assertApproxEqAbs(vault.convertToAssets(vault.balanceOf(treasury)), 10 * ONE_USDC, 1);
    }

    function test_setPerformanceFee_settlesUnderOldFee() public {
        _deposit(alice, 1_000 * ONE_USDC);
        usdc.mint(address(vault), 100 * ONE_USDC); // yield
        vm.prank(owner);
        vault.setPerformanceFee(0);
        assertApproxEqAbs(vault.convertToAssets(vault.balanceOf(treasury)), 10 * ONE_USDC, 1);
    }

    function test_feeBounds() public {
        vm.startPrank(owner);
        vm.expectRevert(TidewaterVault.FeeTooHigh.selector);
        vault.setPerformanceFee(2_001);
        vm.expectRevert(TidewaterVault.FeeRecipientNotSet.selector);
        vault.setFeeRecipient(address(0));
        vm.stopPrank();
    }

    /*//////////////////////////////////////////////////////////////
                           INFLATION ATTACK
    //////////////////////////////////////////////////////////////*/

    function test_inflationAttack_isUnprofitable() public {
        address attacker = makeAddr("attacker");
        _fund(attacker, 10_000 * ONE_USDC + 1);

        // Attacker front-runs the first depositor: 1 wei deposit + large donation.
        _deposit(attacker, 1);
        vm.prank(attacker);
        assertTrue(usdc.transfer(address(vault), 10_000 * ONE_USDC));

        uint256 victimShares = _deposit(alice, 10_000 * ONE_USDC);
        assertGt(victimShares, 0);

        // Victim loses nothing (beyond rounding); the attack is strictly unprofitable: the 1e12 virtual
        // shares capture half of the donation, and the performance fee takes 10% of the "yield".
        assertApproxEqRel(vault.previewRedeem(victimShares), 10_000 * ONE_USDC, 1e12); // within 0.0001%
        vm.startPrank(attacker);
        uint256 recovered = vault.redeem(vault.balanceOf(attacker), attacker, attacker);
        vm.stopPrank();
        assertGe(vault.previewRedeem(victimShares) + 1, 10_000 * ONE_USDC);
        assertLt(recovered, (10_000 * ONE_USDC + 1) / 2); // attacker loses more than half of what they put in
    }

    /*//////////////////////////////////////////////////////////////
                            ACCESS CONTROL
    //////////////////////////////////////////////////////////////*/

    function test_accessControl() public {
        vm.startPrank(alice);
        vm.expectRevert(TidewaterVault.Unauthorized.selector);
        vault.allocate(1);
        vm.expectRevert(TidewaterVault.Unauthorized.selector);
        vault.deallocate(1);
        vm.expectRevert(TidewaterVault.Unauthorized.selector);
        vault.pause();
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.setStrategy(IStrategy(address(0)));
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.setPerformanceFee(0);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice));
        vault.setDepositCap(0);
        vm.stopPrank();

        vm.prank(alice);
        vm.expectRevert(LendingPoolStrategy.OnlyVault.selector);
        strategy.withdraw(1, alice);
    }

    /*//////////////////////////////////////////////////////////////
                                  FUZZ
    //////////////////////////////////////////////////////////////*/

    /// @dev For every entry point, the preview taken right before the call equals the call's result,
    ///      even with strategy yield and a pending fee.
    function testFuzz_previewsAreExact(uint96 seed, uint96 amount, uint32 elapsed, uint8 op) public {
        uint256 initial = bound(seed, 1, 500_000 * ONE_USDC);
        _deposit(alice, initial);
        vm.prank(keeper);
        vault.allocate(initial / 2);
        _accrueInterest(bound(elapsed, 0, 2 * 365 days));

        op = op % 4;
        if (op == 0) {
            uint256 assets = bound(amount, 0, 400_000 * ONE_USDC);
            uint256 preview = vault.previewDeposit(assets);
            assertEq(_deposit(bob, assets), preview);
        } else if (op == 1) {
            uint256 shares = bound(amount, 0, 400_000e18);
            uint256 preview = vault.previewMint(shares);
            vm.prank(bob);
            assertEq(vault.mint(shares, bob), preview);
        } else if (op == 2) {
            uint256 assets = bound(amount, 0, vault.maxWithdraw(alice));
            uint256 preview = vault.previewWithdraw(assets);
            vm.prank(alice);
            assertEq(vault.withdraw(assets, alice, alice), preview);
        } else {
            uint256 shares = bound(amount, 0, vault.maxRedeem(alice));
            uint256 preview = vault.previewRedeem(shares);
            vm.prank(alice);
            assertEq(vault.redeem(shares, alice, alice), preview);
        }
    }

    /// @dev Depositors can always exit fully (to the wei, minus rounding in the vault's favor) when liquid.
    function testFuzz_fullExit(uint96 a, uint96 b, uint32 elapsed) public {
        uint256 assetsA = bound(a, 1, 500_000 * ONE_USDC);
        uint256 assetsB = bound(b, 1, 500_000 * ONE_USDC);
        _deposit(alice, assetsA);
        _deposit(bob, assetsB);
        vm.prank(keeper);
        vault.allocate((assetsA + assetsB) / 2);
        _accrueInterest(bound(elapsed, 0, 365 days));

        vm.startPrank(alice);
        uint256 outA = vault.redeem(vault.maxRedeem(alice), alice, alice);
        vm.stopPrank();
        vm.startPrank(bob);
        uint256 outB = vault.redeem(vault.maxRedeem(bob), bob, bob);
        vm.stopPrank();

        assertGe(outA + 2, assetsA);
        assertGe(outB + 2, assetsB);
        assertEq(vault.balanceOf(alice), 0);
        assertEq(vault.balanceOf(bob), 0);
    }
}
