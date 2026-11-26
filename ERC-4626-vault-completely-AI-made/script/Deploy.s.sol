// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {TidewaterVault} from "../src/TidewaterVault.sol";
import {LendingPoolStrategy} from "../src/strategies/LendingPoolStrategy.sol";
import {ILendingPool} from "../src/interfaces/ILendingPool.sol";

/// @notice Deploys a TidewaterVault and its LendingPoolStrategy.
/// @dev Env: ASSET, LENDING_POOL, OWNER, FEE_RECIPIENT, PERFORMANCE_FEE_BPS, DEPOSIT_CAP.
///      The broadcaster is set as owner initially so it can wire the strategy, then ownership is handed
///      to OWNER through Ownable2Step (OWNER must call acceptOwnership()).
contract Deploy is Script {
    function run() external returns (TidewaterVault vault, LendingPoolStrategy strategy) {
        address asset = vm.envAddress("ASSET");
        address lendingPool = vm.envAddress("LENDING_POOL");
        address finalOwner = vm.envAddress("OWNER");
        address feeRecipient = vm.envAddress("FEE_RECIPIENT");
        uint256 performanceFee = vm.envOr("PERFORMANCE_FEE_BPS", uint256(1_000));
        uint256 depositCap = vm.envOr("DEPOSIT_CAP", type(uint256).max);

        vm.startBroadcast();
        address deployer = msg.sender;

        vault = new TidewaterVault(
            IERC20(asset), "Tidewater USDC", "twUSDC", deployer, feeRecipient, performanceFee, depositCap
        );
        strategy = new LendingPoolStrategy(asset, address(vault), ILendingPool(lendingPool));
        vault.setStrategy(strategy);
        vault.transferOwnership(finalOwner);

        vm.stopBroadcast();

        console.log("TidewaterVault:", address(vault));
        console.log("LendingPoolStrategy:", address(strategy));
    }
}
