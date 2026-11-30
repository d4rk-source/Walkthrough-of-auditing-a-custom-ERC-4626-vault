// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

// erc4626-audit-kit harness for TidewaterVault.
// Run:  python3 lib/erc4626-audit-kit/report/audit4626.py --match-contract Audit4626 --md erc4626-report.md

import {ERC4626StatefulSuite} from "erc4626-audit-kit/ERC4626StatefulSuite.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {TidewaterVault} from "../src/TidewaterVault.sol";
import {LendingPoolStrategy} from "../src/strategies/LendingPoolStrategy.sol";
import {MockERC20} from "./mocks/MockERC20.sol";
import {MockLendingPool} from "./mocks/MockLendingPool.sol";

/// @dev Shared setup, mirroring test/TidewaterVault.t.sol: 6-decimal USDC mock, lending pool, strategy.
///      The kit test contract is the vault owner and keeper. After seeding, half of the idle assets are
///      allocated to the strategy so exits exercise the strategy-liquidity path.
abstract contract TidewaterSetup is ERC4626StatefulSuite {
    address internal constant TREASURY = address(0x7EA5);

    MockERC20 internal usdc;
    MockLendingPool internal pool;
    LendingPoolStrategy internal strategy;

    function performanceFeeBps() internal pure virtual returns (uint256);

    function deployVault() internal override returns (address) {
        usdc = new MockERC20("USD Coin", "USDC", 6);
        pool = new MockLendingPool();
        pool.setApr(address(usdc), 0); // yield comes from simulateYield; unbacked interest would just be illiquidity
        TidewaterVault v = new TidewaterVault(
            IERC20(address(usdc)), "Tidewater USDC", "twUSDC", address(this), TREASURY, performanceFeeBps(), type(uint256).max
        );
        strategy = new LendingPoolStrategy(address(usdc), address(v), pool);
        v.setStrategy(strategy);
        v.setKeeper(address(this));
        return address(v);
    }

    /// @dev Seed as usual, then move half of the idle assets into the strategy.
    function _seed() internal override {
        super._seed();
        uint256 idle = usdc.balanceOf(address(vault));
        if (idle > 1) TidewaterVault(address(vault)).allocate(idle / 2);
    }

    /// @dev Real loss: idle underlying disappears from the vault (totalAssets drops).
    function simulateLoss(uint256 amount) internal override returns (bool) {
        uint256 idle = usdc.balanceOf(address(vault));
        usdc.burn(address(vault), amount < idle ? amount : idle);
        return true;
    }
}

/// @notice Production-like config: 10% performance fee minted to the treasury.
contract Audit4626_Tidewater is TidewaterSetup {
    function performanceFeeBps() internal pure override returns (uint256) {
        return 1_000;
    }

    /// @dev Fee shares are minted to the treasury on every interaction, so E05/E08 don't apply.
    function hasFees() internal pure override returns (bool) {
        return true;
    }
}

/// @notice Same vault with the fee off, so share-price monotonicity (E05) and exact supply moves (E08)
///         are checked too.
contract Audit4626_TidewaterNoFee is TidewaterSetup {
    function performanceFeeBps() internal pure override returns (uint256) {
        return 0;
    }
}
