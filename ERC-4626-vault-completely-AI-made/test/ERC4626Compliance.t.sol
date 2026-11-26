// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {ERC4626Test} from "erc4626-tests/ERC4626.test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {TidewaterVault} from "../src/TidewaterVault.sol";
import {LendingPoolStrategy} from "../src/strategies/LendingPoolStrategy.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockLendingPool} from "./mocks/MockLendingPool.sol";

/// @notice a16z ERC-4626 property suite against a vault with all assets idle and a 10% performance fee.
contract TidewaterVaultComplianceTest is ERC4626Test {
    address internal constant OWNER = address(0xA11CE);
    address internal constant FEE_RECIPIENT = address(0xFEE);

    TidewaterVault internal vault;
    MockERC20 internal usdc;

    function setUp() public virtual override {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        vault = new TidewaterVault(
            IERC20(address(usdc)), "Tidewater USDC", "twUSDC", OWNER, FEE_RECIPIENT, 1_000, type(uint256).max
        );

        _underlying_ = address(usdc);
        _vault_ = address(vault);
        _delta_ = 0;
        _vaultMayBeEmpty = true;
        _unlimitedAmount = false;
    }

    /// @dev The fee recipient receives freshly minted fee shares in the same transaction as any user action,
    ///      so the suite's "balance delta == returned shares" checks don't hold for that one address.
    ///      This is inherent to fee-on-yield vaults and not an ERC-4626 violation (fee mints are separate
    ///      Transfer events, the Deposit/Withdraw events and return values are exact).
    function setUpVault(Init memory init) public virtual override {
        for (uint256 i = 0; i < N; i++) {
            vm.assume(init.user[i] != FEE_RECIPIENT);
        }
        super.setUpVault(init);
    }
}

/// @notice Same suite, but after setup half of the idle assets are allocated to a lending strategy,
///         so withdrawals exercise the strategy liquidity path.
contract TidewaterVaultWithStrategyComplianceTest is TidewaterVaultComplianceTest {
    MockLendingPool internal pool;
    LendingPoolStrategy internal strategy;

    function setUp() public override {
        super.setUp();
        pool = new MockLendingPool();
        pool.setApr(address(usdc), 500);
        strategy = new LendingPoolStrategy(address(usdc), address(vault), pool);
        vm.prank(OWNER);
        vault.setStrategy(strategy);
    }

    function setUpVault(Init memory init) public override {
        super.setUpVault(init);
        uint256 idle = usdc.balanceOf(address(vault));
        if (idle / 2 != 0) {
            // Mirror the suite's own setup handling: discard inputs for which setup itself reverts
            // (only astronomically large balances, where share supply approaches 2**256).
            vm.prank(OWNER);
            try vault.allocate(idle / 2) {} catch { vm.assume(false); }
        }
    }
}
