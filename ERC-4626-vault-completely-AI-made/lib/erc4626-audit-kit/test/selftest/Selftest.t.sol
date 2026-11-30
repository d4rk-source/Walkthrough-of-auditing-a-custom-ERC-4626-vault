// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC4626StatefulSuite} from "../../src/ERC4626StatefulSuite.sol";
import "./Vaults.sol";

// One harness per reference vault runs both phases: test_* (phase 1) and invariant_* (phase 2).

/// @dev All reference vaults report totalAssets() == asset.balanceOf(vault), so a loss can be
///      simulated by cutting the vault's balance.
abstract contract RefHarness is ERC4626StatefulSuite {
    function simulateLoss(uint256 amount) internal override returns (bool) {
        uint256 bal = asset.balanceOf(address(vault));
        deal(address(asset), address(vault), bal > amount ? bal - amount : 0);
        return true;
    }
}

contract Selftest_Good is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new GoodVault(address(new MockToken())));
    }
}

contract Selftest_Solmate is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new SolmateVault(address(new MockToken())));
    }
}

contract Selftest_BadWithdrawRounding is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new BadWithdrawRoundingVault(address(new MockToken())));
    }
}

contract Selftest_BadMaxDeposit is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new BadMaxDepositVault(address(new MockToken())));
    }
}

contract Selftest_BadAllowance is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new BadAllowanceVault(address(new MockToken())));
    }
}

contract Selftest_BadFeePreview is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new BadFeePreviewVault(address(new MockToken())));
    }
}

contract Selftest_BadMaxDependsOnBalance is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new BadMaxDependsOnBalanceVault(address(new MockToken())));
    }
}

contract Selftest_BadEvent is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new BadEventVault(address(new MockToken())));
    }
}

contract Selftest_BadFeeAccrual is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new BadFeeAccrualVault(address(new MockToken())));
    }

    // What an auditor sets for a fee-charging vault: E05/E08 don't apply.
    function hasFees() internal pure override returns (bool) {
        return true;
    }
}

contract Selftest_BadInsolvent is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new BadInsolventVault(address(new MockToken())));
    }
}

contract Selftest_BadTransferMint is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new BadTransferMintVault(address(new MockToken())));
    }
}

contract Selftest_LiquidityCappedMaxRedeem is RefHarness {
    function deployVault() internal override returns (address) {
        return address(new LiquidityCappedMaxRedeemVault(address(new MockToken())));
    }
}
