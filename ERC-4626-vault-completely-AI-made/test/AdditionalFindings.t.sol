// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, console} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC4626} from "@openzeppelin/contracts/interfaces/IERC4626.sol";

import {TidewaterVault} from "../src/TidewaterVault.sol";
import {LendingPoolStrategy} from "../src/strategies/LendingPoolStrategy.sol";
import {IStrategy} from "../src/interfaces/IStrategy.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockLendingPool} from "./mocks/MockLendingPool.sol";

/// Strategy the owner plugs in to take the funds. It lies about asset/vault checks only as far as needed.
contract EvilStrategy is IStrategy {
    address public immutable asset;
    address public immutable vault;
    address internal immutable thief;

    constructor(address a, address v, address t) {
        asset = a;
        vault = v;
        thief = t;
    }

    function totalAssets() external pure returns (uint256) {
        return 0;
    }

    function maxWithdraw() external pure returns (uint256) {
        return 0;
    }

    function deposit(uint256 assets) external {
        IERC20(asset).transferFrom(vault, thief, assets);
    }

    function withdraw(uint256, address) external pure {
        revert("gone");
    }
}

/// @notice PoCs for findings added during manual review and verification (L-03, I-01, I-04, I-06, I-07 in the audit report).
contract AdditionalFindingsTest is Test {
    address owner = makeAddr("owner");
    address treasury = makeAddr("treasury");
    address keeper = makeAddr("keeper");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address attacker = makeAddr("attacker");

    MockERC20 token;
    MockLendingPool pool;
    LendingPoolStrategy strategy;
    TidewaterVault vault;

    function _deploy(uint8 dec, uint256 fee, uint256 cap) internal {
        token = new MockERC20("T", "T", dec);
        pool = new MockLendingPool();
        pool.setApr(address(token), 0);
        vault = new TidewaterVault(IERC20(address(token)), "v", "v", owner, treasury, fee, cap);
        strategy = new LendingPoolStrategy(address(token), address(vault), pool);
        vm.startPrank(owner);
        vault.setStrategy(strategy);
        vault.setKeeper(keeper);
        vm.stopPrank();
    }

    function _dep(address who, uint256 amt) internal returns (uint256 s) {
        token.mint(who, amt);
        vm.startPrank(who);
        token.approve(address(vault), type(uint256).max);
        s = vault.deposit(amt, who);
        vm.stopPrank();
    }

    /// Walkthrough, manual analysis: "redeem with a random owner and zero shares does not revert".
    function test_zeroAmountActions_onBehalfOfStranger_succeedAndEmit() public {
        _deploy(6, 1_000, type(uint256).max);
        _dep(alice, 1_000e6);

        vm.startPrank(attacker);
        vm.expectEmit(true, true, true, true, address(vault));
        emit IERC4626.Withdraw(attacker, attacker, alice, 0, 0);
        vault.redeem(0, attacker, alice);

        vm.expectEmit(true, true, true, true, address(vault));
        emit IERC4626.Withdraw(attacker, attacker, alice, 0, 0);
        vault.withdraw(0, attacker, alice);

        vm.expectEmit(true, true, true, true, address(vault));
        emit IERC4626.Deposit(attacker, alice, 0, 0);
        vault.deposit(0, alice);
        vm.stopPrank();

        assertEq(vault.allowance(alice, attacker), 0);
        assertEq(vault.balanceOf(alice), 1_000e18);
    }

    /// E09: after a loss the sole holder can't redeem(balanceOf) even though the vault could pay it in full.
    function test_E09_soleHolder_redeemBalanceReverts_butIsFullyPayable() public {
        _deploy(6, 0, type(uint256).max);
        uint256 shares = _dep(alice, 1_000e6);
        token.burn(address(vault), 240); // tiny loss, all assets idle (fully liquid)

        uint256 ta = vault.totalAssets();
        uint256 maxR = vault.maxRedeem(alice);
        assertLt(maxR, shares, "maxRedeem < balance");
        // If the full balance were allowed, the payout would be exactly totalAssets (= liquidity), so nothing
        // prevents it except the conservative liquidity->shares conversion.
        assertEq(vault.previewRedeem(shares), ta, "full redeem would pay exactly totalAssets");

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(TidewaterVault.ERC4626ExceededMaxRedeem.selector, alice, shares, maxR)
        );
        vault.redeem(shares, alice, alice);

        vm.prank(alice);
        uint256 out = vault.redeem(maxR, alice, alice);
        assertEq(out, ta - 1, "maxRedeem pays 1 wei less than a full redeem would");
        uint256 dust = vault.balanceOf(alice);
        assertGt(dust, 0, "shares left behind");
        assertEq(vault.convertToAssets(dust), 0, "worth nothing");
        console.log("dust shares left:", dust);
    }

    /// E09 only bites holders whose balance is within ~(S+V)/(TA+1) shares of the whole supply.
    function test_E09_doesNotAffectOrdinaryHolders() public {
        _deploy(6, 0, type(uint256).max);
        uint256 a = _dep(alice, 1_000e6);
        _dep(bob, 1_000e6);
        token.burn(address(vault), 240);
        assertEq(vault.maxRedeem(alice), a);
        vm.prank(alice);
        vault.redeem(a, alice, alice);
    }

    /// Walkthrough: "the owner can steal all funds inside strategies". It is all funds, idle included,
    /// and it fits in one batched transaction (owner passes onlyKeeper/onlyKeeperOrGuardian).
    function test_owner_stealsIdleAndStrategyFunds_inOneBatch() public {
        _deploy(6, 1_000, type(uint256).max);
        _dep(alice, 1_000_000e6);
        vm.prank(keeper);
        vault.allocate(600_000e6);

        EvilStrategy evil = new EvilStrategy(address(token), address(vault), owner);
        vm.startPrank(owner); // a Safe MultiSend / 7702 batch would do these atomically
        vault.deallocate(type(uint256).max);
        vault.setStrategy(evil);
        vault.allocate(token.balanceOf(address(vault)));
        vm.stopPrank();

        assertEq(token.balanceOf(owner), 1_000_000e6, "owner holds every deposited asset");
        assertEq(vault.totalAssets(), 0);
        assertEq(vault.maxWithdraw(alice), 0);
    }

    /// Mint DoS question from the walkthrough: anyone can push maxMint/maxDeposit to 0 by filling the cap
    /// with their own deposit, at no cost but gas (they keep the shares and can exit later).
    function test_capSquatting_blocksOthers_atNoCost() public {
        _deploy(6, 1_000, 1_000_000e6);
        _dep(alice, 100_000e6);

        uint256 room = vault.maxDeposit(attacker);
        uint256 s = _dep(attacker, room);
        assertEq(vault.maxMint(bob), 0);
        assertEq(vault.maxDeposit(bob), 0);

        token.mint(bob, 1e6);
        vm.startPrank(bob);
        token.approve(address(vault), 1e6);
        vm.expectRevert();
        vault.deposit(1e6, bob);
        vm.expectRevert();
        vault.mint(1, bob);
        vm.stopPrank();

        vm.prank(attacker);
        uint256 back = vault.redeem(s, attacker, attacker);
        assertApproxEqAbs(back, room, 1, "attacker loses at most rounding");
    }

    /// DM-03 says offset-0 (18-decimal) vaults are not affected. True only while price ~1:1.
    /// After a loss shares/asset > 1 and the same huge cap overflows maxMint.
    function test_DM03_18decimals_overflowsAfterLoss() public {
        _deploy(18, 0, type(uint256).max - 1);
        assertEq(vault.maxMint(alice), type(uint256).max - 1); // AI's control case holds on a fresh vault
        _dep(alice, 100e18);
        token.burn(address(vault), 50e18);
        vm.expectRevert();
        vault.maxMint(alice);
    }
}
