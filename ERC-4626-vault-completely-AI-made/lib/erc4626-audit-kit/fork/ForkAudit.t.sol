// SPDX-License-Identifier: MIT
pragma solidity ^0.8.13;

import {ERC4626StatefulSuite} from "../src/ERC4626StatefulSuite.sol";

/// @notice Zero-code harness for deployed vaults. Driven by env vars (see report/audit4626.py --fork):
///         VAULT (required), RPC_URL (required), FORK_BLOCK (optional, default latest).
contract ForkAudit is ERC4626StatefulSuite {
    bool private forked;

    function deployVault() internal override returns (address) {
        if (!forked) {
            uint256 blk = vm.envOr("FORK_BLOCK", uint256(0));
            if (blk == 0) vm.createSelectFork(vm.envString("RPC_URL"));
            else vm.createSelectFork(vm.envString("RPC_URL"), blk);
            forked = true;
        }
        return vm.envAddress("VAULT");
    }

    /// @dev A live vault cannot be redeployed empty, so first-depositor checks are skipped.
    function canDeployFreshVault() internal pure override returns (bool) {
        return false;
    }
}
