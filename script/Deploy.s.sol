// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import { Script, console2 } from "forge-std/Script.sol";
import { MultiSigWallet } from "../src/MultiSigWallet.sol";

/**
 * @title Deploy
 * @notice Deploys a MultiSigWallet from environment configuration.
 * @dev Required environment variables:
 *      - OWNERS:    comma-separated owner addresses, for example
 *                   0x1111...,0x2222...,0x3333...
 *      - THRESHOLD: number of approvals required to execute a transaction.
 *      Optional:
 *      - PRIVATE_KEY: when set, this key is used as the deployer. When it is not set,
 *        the sender comes from the --private-key or --account flag on the forge command.
 *
 *      No key is ever written in this file.
 */
contract Deploy is Script {
    function run() external returns (MultiSigWallet wallet) {
        address[] memory owners = _parseOwners(vm.envString("OWNERS"));
        uint256 threshold = vm.envUint("THRESHOLD");

        _validate(owners, threshold);

        uint256 privateKey = vm.envOr("PRIVATE_KEY", uint256(0));

        if (privateKey != 0) {
            vm.startBroadcast(privateKey);
        } else {
            vm.startBroadcast();
        }

        wallet = new MultiSigWallet(owners, threshold);

        vm.stopBroadcast();

        _logDeployment(address(wallet), owners, threshold);
    }

    /// @dev Reverts when the configuration cannot produce a useful wallet.
    function _validate(address[] memory owners, uint256 threshold) internal pure {
        require(owners.length > 0, "Deploy: OWNERS is empty");
        require(threshold > 0, "Deploy: THRESHOLD must be greater than zero");
        require(threshold <= owners.length, "Deploy: THRESHOLD exceeds owner count");

        // The loops only inspect the in-memory owner list and are bounded by its length.
        bool valid = true;
        for (uint256 i; i < owners.length; ++i) {
            valid = valid && owners[i] != address(0);

            for (uint256 j = i + 1; j < owners.length; ++j) {
                valid = valid && owners[i] != owners[j];
            }
        }
        require(valid, "Deploy: owner is the zero address or is a duplicate");
    }

    /// @dev Reads a comma-separated address list from the environment.
    function _parseOwners(string memory csv) internal view returns (address[] memory owners) {
        string[] memory parts = _split(csv);
        owners = new address[](parts.length);

        for (uint256 i; i < parts.length; ++i) {
            string memory part = _trim(parts[i]);
            require(bytes(part).length == 42, "Deploy: OWNERS entry is not an address");
            owners[i] = vm.parseAddress(part);
        }
    }

    function _split(string memory input) internal pure returns (string[] memory parts) {
        bytes memory raw = bytes(input);
        uint256 count = 1;

        for (uint256 i; i < raw.length; ++i) {
            if (raw[i] == ",") ++count;
        }

        parts = new string[](count);

        uint256 start;
        uint256 index;

        for (uint256 i; i <= raw.length; ++i) {
            if (i == raw.length || raw[i] == ",") {
                parts[index++] = _slice(raw, start, i);
                start = i + 1;
            }
        }
    }

    function _trim(string memory input) internal pure returns (string memory) {
        bytes memory raw = bytes(input);
        uint256 begin;
        uint256 end = raw.length;

        while (begin < end && (raw[begin] == " " || raw[begin] == "\t")) ++begin;
        while (end > begin && (raw[end - 1] == " " || raw[end - 1] == "\t")) --end;

        return _slice(raw, begin, end);
    }

    function _slice(bytes memory raw, uint256 begin, uint256 end)
        internal
        pure
        returns (string memory)
    {
        bytes memory out = new bytes(end - begin);

        for (uint256 i; i < out.length; ++i) {
            out[i] = raw[begin + i];
        }

        return string(out);
    }

    /// @dev Prints the deployment result to the console.
    function _logDeployment(address wallet, address[] memory owners, uint256 threshold)
        internal
        pure
    {
        console2.log("MultiSigWallet deployed at:", wallet);
        console2.log("Required approvals:", threshold);
        console2.log("Owner count:", owners.length);

        for (uint256 i; i < owners.length; ++i) {
            console2.log("Owner:", owners[i]);
        }
    }
}
