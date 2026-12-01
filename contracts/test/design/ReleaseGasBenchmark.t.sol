// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ITokenJar} from "../../src/interfaces/ITokenJar.sol";
import {TokenJar} from "../../src/tjar/TokenJar.sol";
import {ExchangeReleaser} from "../../src/tjar/ExchangeReleaser.sol";
import {MockERC20} from "../../src/mocks/MockERC20.sol";

contract BenchmarkSyncRecipient {
    function syncUsdc() external {}
}

/// @notice Measures the current releaser with simple local tokens; not a cap or a future-path benchmark.
contract ReleaseGasBenchmarkTest is Test {
    event ReleaseGas(uint256 tokenCount, uint256 gasUsed);

    function test_CurrentReleaserGasForDifferentTokenCounts() public {
        uint256[6] memory counts = [uint256(1), 4, 8, 16, 32, 64];
        for (uint256 i; i < counts.length; ++i) {
            MockERC20 resource = new MockERC20("USDC", "USDC", 6);
            TokenJar jar = new TokenJar(address(this));
            BenchmarkSyncRecipient receiver = new BenchmarkSyncRecipient();
            ExchangeReleaser releaser =
                new ExchangeReleaser(ITokenJar(address(jar)), Currency.wrap(address(resource)), address(receiver), 500e6);
            jar.setReleaser(address(releaser));
            resource.mint(address(this), 500e6);
            resource.approve(address(releaser), 500e6);
            Currency[] memory assets = new Currency[](counts[i]);
            for (uint256 j; j < counts[i]; ++j) {
                MockERC20 token = new MockERC20("Token", "TKN", 18);
                token.mint(address(jar), 1e18);
                assets[j] = Currency.wrap(address(token));
            }
            // Creation and minting above warm accounts and slots in the test transaction.
            // Reset them to approximate a standalone release transaction's cold accesses.
            vm.cool(address(resource));
            vm.cool(address(jar));
            vm.cool(address(releaser));
            vm.coolSlot(address(releaser), bytes32(uint256(0)));
            vm.coolSlot(address(jar), bytes32(uint256(1)));
            vm.coolSlot(address(resource), keccak256(abi.encode(address(this), uint256(3))));
            vm.coolSlot(address(resource), keccak256(abi.encode(address(receiver), uint256(3))));
            bytes32 allowances = keccak256(abi.encode(address(this), uint256(4)));
            vm.coolSlot(address(resource), keccak256(abi.encode(address(releaser), allowances)));
            for (uint256 j; j < counts[i]; ++j) {
                address token = Currency.unwrap(assets[j]);
                vm.cool(token);
                vm.coolSlot(token, keccak256(abi.encode(address(jar), uint256(3))));
            }

            uint256 beforeGas = gasleft();
            releaser.release(0, assets, address(this), 500e6);
            uint256 used = beforeGas - gasleft();
            emit ReleaseGas(counts[i], used);
            emit log_named_uint("token_count", counts[i]);
            emit log_named_uint("release_gas", used);
            for (uint256 j; j < counts[i]; ++j) {
                assertEq(MockERC20(Currency.unwrap(assets[j])).balanceOf(address(this)), 1e18);
            }
        }
    }
}
