// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {TidewaterVault} from "../src/TidewaterVault.sol";
import {LendingPoolStrategy} from "../src/strategies/LendingPoolStrategy.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockLendingPool} from "./mocks/MockLendingPool.sol";

/// @notice Deterministic gas benchmark for the vault's user and keeper paths.
/// @dev Run with: forge test --match-contract GasBenchmark --isolate
///      Each measured call is recorded with vm.snapshotGasLastCall into snapshots/TidewaterGas.json.
///      --isolate executes every top-level call as its own transaction, so cold/warm storage access
///      and gas refunds match what a real transaction pays.
contract GasBenchmark is Test {
    uint256 internal constant ONE = 1e6;
    string internal constant G = "TidewaterGas";

    address internal owner = makeAddr("owner");
    address internal keeper = makeAddr("keeper");
    address internal treasury = makeAddr("treasury");
    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");

    MockERC20 internal usdc;
    MockLendingPool internal pool;
    LendingPoolStrategy internal strategy;
    TidewaterVault internal vault;

    function setUp() public {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        pool = new MockLendingPool();
        pool.setApr(address(usdc), 1_000);

        vault = new TidewaterVault(IERC20(address(usdc)), "Tidewater USDC", "twUSDC", owner, treasury, 1_000, 1e30);
        strategy = new LendingPoolStrategy(address(usdc), address(vault), pool);

        vm.startPrank(owner);
        vault.setStrategy(strategy);
        vault.setKeeper(keeper);
        vm.stopPrank();

        _fund(alice);
        _fund(bob);

        // Steady state: bob has a position, most of it allocated to the strategy, yield accrued.
        vm.prank(bob);
        vault.deposit(100_000 * ONE, bob);
        vm.prank(keeper);
        vault.allocate(90_000 * ONE);
        _yield(30 days);
    }

    function _fund(address who) internal {
        usdc.mint(who, 10_000_000 * ONE);
        vm.prank(who);
        usdc.approve(address(vault), type(uint256).max);
    }

    function _yield(uint256 elapsed) internal {
        uint256 before = pool.balanceOf(address(usdc), address(strategy));
        skip(elapsed);
        usdc.mint(address(pool), pool.balanceOf(address(usdc), address(strategy)) - before);
    }

    /*////////////////////////////// user actions //////////////////////////////*/

    function test_gas_deposit_firstForUser_withYield() public {
        vm.prank(alice);
        vault.deposit(1_000 * ONE, alice);
        vm.snapshotGasLastCall(G, "deposit_newUser_withYield");
    }

    function test_gas_deposit_repeat_noYield() public {
        vm.prank(alice);
        vault.deposit(1_000 * ONE, alice);
        vm.prank(alice);
        vault.deposit(1_000 * ONE, alice);
        vm.snapshotGasLastCall(G, "deposit_existingUser_noYield");
    }

    function test_gas_mint() public {
        vm.prank(alice);
        vault.mint(1_000e18, alice);
        vm.snapshotGasLastCall(G, "mint_newUser_withYield");
    }

    function test_gas_withdraw_fromIdle() public {
        vm.prank(bob);
        vault.withdraw(1_000 * ONE, bob, bob);
        vm.snapshotGasLastCall(G, "withdraw_fromIdle");
    }

    function test_gas_withdraw_fromStrategy() public {
        vm.prank(bob);
        vault.withdraw(50_000 * ONE, bob, bob);
        vm.snapshotGasLastCall(G, "withdraw_pullsFromStrategy");
    }

    function test_gas_redeem_fromIdle() public {
        vm.prank(bob);
        vault.redeem(1_000e18, bob, bob);
        vm.snapshotGasLastCall(G, "redeem_fromIdle");
    }

    function test_gas_redeem_fromStrategy() public {
        vm.prank(bob);
        vault.redeem(50_000e18, bob, bob);
        vm.snapshotGasLastCall(G, "redeem_pullsFromStrategy");
    }

    /// @dev Typical retail exit: the holder's position is small relative to the vault's idle buffer.
    function test_gas_withdraw_smallHolder() public {
        vm.prank(alice);
        vault.deposit(1_000 * ONE, alice);
        vm.prank(alice);
        vault.withdraw(500 * ONE, alice, alice);
        vm.snapshotGasLastCall(G, "withdraw_smallHolder_fromIdle");
    }

    function test_gas_redeem_smallHolder() public {
        vm.prank(alice);
        uint256 shares = vault.deposit(1_000 * ONE, alice);
        vm.prank(alice);
        vault.redeem(shares, alice, alice);
        vm.snapshotGasLastCall(G, "redeem_smallHolder_fullExit");
    }

    /*////////////////////////////// keeper / admin //////////////////////////////*/

    function test_gas_allocate() public {
        vm.prank(keeper);
        vault.allocate(5_000 * ONE);
        vm.snapshotGasLastCall(G, "allocate");
    }

    function test_gas_deallocate() public {
        vm.prank(keeper);
        vault.deallocate(5_000 * ONE);
        vm.snapshotGasLastCall(G, "deallocate");
    }

    function test_gas_accrueFee() public {
        vault.accrueFee();
        vm.snapshotGasLastCall(G, "accrueFee_withYield");
    }

    /*////////////////////////////// views //////////////////////////////*/

    function test_gas_views() public {
        vault.totalAssets();
        vm.snapshotGasLastCall(G, "view_totalAssets");
        vault.previewDeposit(1_000 * ONE);
        vm.snapshotGasLastCall(G, "view_previewDeposit");
        vault.maxWithdraw(bob);
        vm.snapshotGasLastCall(G, "view_maxWithdraw");
        vault.maxRedeem(bob);
        vm.snapshotGasLastCall(G, "view_maxRedeem");

        vm.prank(alice);
        vault.deposit(1_000 * ONE, alice);
        vault.maxWithdraw(alice);
        vm.snapshotGasLastCall(G, "view_maxWithdraw_smallHolder");
        vault.maxRedeem(alice);
        vm.snapshotGasLastCall(G, "view_maxRedeem_smallHolder");
    }
}
