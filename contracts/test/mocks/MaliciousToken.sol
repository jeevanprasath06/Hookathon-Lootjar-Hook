// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title MaliciousToken
/// @notice Test-only ERC20 that attempts a configurable reentrant call on every transfer.
/// @dev Used to prove that LootJar's `nonReentrant` guard and callback access control hold while
///      a malicious surcharge token is being transferred to the TokenJar during `afterSwap`.
contract MaliciousToken {
    string public name;
    string public symbol;
    uint8 public immutable decimals;
    uint256 public totalSupply;

    mapping(address => uint256) internal _balances;
    mapping(address => mapping(address => uint256)) public allowance;

    address public hook;
    uint8 public mode;
    bool public reentryAttempted;
    bool public reentryBlocked;
    bool public reentrySucceeded;
    bytes4 public lastError;
    mapping(bytes4 => bool) public sawError;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor(string memory _name, string memory _symbol, uint8 _decimals) {
        name = _name;
        symbol = _symbol;
        decimals = _decimals;
    }

    function configure(address _hook, uint8 _mode) external {
        hook = _hook;
        mode = _mode;
        reentryAttempted = false;
        reentryBlocked = false;
        reentrySucceeded = false;
        lastError = bytes4(0);
        sawError[bytes4(0)] = false;
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }

    function mint(address to, uint256 amount) external {
        totalSupply += amount;
        _balances[to] += amount;
        emit Transfer(address(0), to, amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _attemptReentry();
        _balances[msg.sender] -= amount;
        _balances[to] += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            allowance[from][msg.sender] = allowed - amount;
        }
        _balances[from] -= amount;
        _balances[to] += amount;
        emit Transfer(from, to, amount);
        return true;
    }

    function _attemptReentry() private {
        if (hook == address(0) || mode == 0 || reentryAttempted) return;
        reentryAttempted = true;

        if (mode == 1) {
            _call(abi.encodeWithSignature("claimUsdc()"));
        } else if (mode == 2) {
            _call(abi.encodeWithSignature("claimRewards()"));
        } else if (mode == 3) {
            _call(abi.encodeWithSignature("syncUsdc()"));
        } else if (mode == 4) {
            _call(abi.encodeWithSignature("claimRoll(uint256)", 0));
        } else if (mode == 5) {
            _call(
                abi.encodeWithSignature(
                    "afterSwap(address,(address,address,uint24,int24,address),(bool,int256,uint160),int256,bytes)",
                    address(this),
                    address(0),
                    address(0),
                    uint24(0),
                    int24(0),
                    address(0),
                    false,
                    int256(0),
                    uint160(0),
                    int256(0),
                    ""
                )
            );
        } else if (mode == 6) {
            _call(
                abi.encodeWithSignature(
                    "beforeSwap(address,(address,address,uint24,int24,address),(bool,int256,uint160),bytes)",
                    address(this),
                    address(0),
                    address(0),
                    uint24(0),
                    int24(0),
                    address(0),
                    false,
                    int256(0),
                    uint160(0),
                    ""
                )
            );
        } else if (mode == 7) {
            _call(abi.encodeWithSignature("unlockCallback(bytes)", ""));
        } else {
            _call(
                abi.encodeWithSignature(
                    "donateLpReserve((address,address,uint24,int24,address),uint256)",
                    address(0),
                    address(0),
                    uint24(0),
                    int24(0),
                    address(0),
                    0
                )
            );
        }
    }

    function _call(bytes memory data) private {
        (bool success, bytes memory reason) = hook.call(data);
        if (success) {
            reentrySucceeded = true;
            lastError = bytes4(0);
        } else {
            reentryBlocked = true;
            if (reason.length >= 4) {
                bytes4 selector;
                assembly ("memory-safe") {
                    selector := mload(add(reason, 0x20))
                }
                lastError = selector;
                sawError[selector] = true;
            }
        }
    }
}
