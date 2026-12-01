// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title SpoofToken
/// @notice Test-only ERC20 whose `balanceOf` can under-report to one configured caller.
/// @dev Used to exercise LootJar's `SurchargeSkipped` safety branch without corrupting the
///      PoolManager's own accounting (the PoolManager sees the real balance).
contract SpoofToken {
    string public name;
    string public symbol;
    uint8 public immutable decimals;
    uint256 public totalSupply;

    mapping(address => uint256) internal _balances;
    mapping(address => mapping(address => uint256)) public allowance;

    address public spoofer;
    bool public spoof;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor(string memory _name, string memory _symbol, uint8 _decimals) {
        name = _name;
        symbol = _symbol;
        decimals = _decimals;
    }

    function setSpoof(address _spoofer, bool _spoof) external {
        spoofer = _spoofer;
        spoof = _spoof;
    }

    function balanceOf(address account) external view returns (uint256) {
        if (spoof && msg.sender == spoofer) return 0;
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
}
