// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {Currency} from "@uniswap/v4-core/src/types/Currency.sol";
import {ITokenJar} from "../../src/interfaces/ITokenJar.sol";
import {TokenJar} from "../../src/tjar/TokenJar.sol";
import {ExchangeReleaser} from "../../src/tjar/ExchangeReleaser.sol";
import {SurchargeAccounting} from "../../src/tjar/SurchargeAccounting.sol";
import {MockERC20} from "../../src/mocks/MockERC20.sol";

contract CallbackAccountingHook {
    MockERC20 public immutable usdc;
    SurchargeAccounting public immutable surchargeAccounting;
    uint256 public curatedLpReserveUsdc;
    uint256 public received;

    constructor(MockERC20 _usdc, ITokenJar jar) {
        usdc = _usdc;
        surchargeAccounting = new SurchargeAccounting(address(this), jar);
    }
    function owner() external view returns (address) { return address(this); }
    function record(bytes32 pool, address token, uint256 amount) external {
        surchargeAccounting.record(pool, token, amount);
    }
    function syncUsdc() external {
        uint256 balance = usdc.balanceOf(address(this));
        if (balance > received) {
            uint256 incoming = balance - received;
            received = balance;
            curatedLpReserveUsdc += incoming - incoming * 70 / 100;
        }
    }
}

contract GenerationCallbackToken {
    mapping(address => uint256) public balanceOf;
    CallbackAccountingHook public immutable hook;
    address public immutable jar;
    bytes32 public immutable pool;
    constructor(CallbackAccountingHook _hook, address _jar, bytes32 _pool) {
        hook = _hook;
        jar = _jar;
        pool = _pool;
        balanceOf[_jar] = 1;
    }
    function transfer(address recipient, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[recipient] += amount;
        // Simulates a new contribution credited after this token's release is sealed.
        balanceOf[jar] += 1;
        hook.record(pool, address(this), 1);
        return true;
    }
}

contract ReleaseGenerationCallbackTest is Test {
    function test_CallbackContributionIsNotConsumedByTheCurrentSale() public {
        MockERC20 usdc = new MockERC20("USD", "USD", 6);
        TokenJar jar = new TokenJar(address(this));
        CallbackAccountingHook hook = new CallbackAccountingHook(usdc, ITokenJar(address(jar)));
        bytes32 pool = bytes32(uint256(1));
        GenerationCallbackToken token = new GenerationCallbackToken(hook, address(jar), pool);
        hook.record(pool, address(token), 1);
        ExchangeReleaser releaser = new ExchangeReleaser(
            ITokenJar(address(jar)), Currency.wrap(address(usdc)), address(hook), 500e6
        );
        jar.setReleaser(address(releaser));
        usdc.mint(address(this), 500e6);
        usdc.approve(address(releaser), 500e6);
        Currency[] memory assets = new Currency[](1);
        assets[0] = Currency.wrap(address(token));
        releaser.release(0, assets, address(this), 500e6);
        SurchargeAccounting ledger = hook.surchargeAccounting();
        assertEq(ledger.saleEpoch(1, address(token)), 1);
        assertEq(ledger.contribution(address(token), 0, pool), 1);
        assertEq(ledger.contribution(address(token), 1, pool), 1);
        assertEq(token.balanceOf(address(jar)), 1);
        assertEq(token.balanceOf(address(this)), 1);
        assertEq(ledger.saleBudget(1), 150e6);
    }
}
