// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {MockUSDT} from "./MockUSDT.sol";

contract MockAToken is ERC20 {
    address public immutable pool;

    constructor() ERC20("Aave USDT", "aUSDT") {
        pool = msg.sender;
    }

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        require(msg.sender == pool);
        _mint(to, amount);
    }

    function burn(address from, uint256 amount) external {
        require(msg.sender == pool);
        _burn(from, amount);
    }
}

/// @notice The two Aave v3 Pool calls the society uses, one aToken per USDT, plus test switches.
contract MockAavePool {
    MockUSDT public immutable usdt;
    MockAToken public immutable aToken;
    bool public refuseSupply;

    constructor(MockUSDT usdt_) {
        usdt = usdt_;
        aToken = new MockAToken();
    }

    function setRefuseSupply(bool refuse) external {
        refuseSupply = refuse;
    }

    /// @dev Interest: more aTokens for a holder, backed by freshly minted USDT.
    function accrue(address holder, uint256 amount) external {
        usdt.mint(address(this), amount);
        aToken.mint(holder, amount);
    }

    function supply(address asset, uint256 amount, address onBehalfOf, uint16) external {
        require(asset == address(usdt) && !refuseSupply, "supply refused");
        usdt.transferFrom(msg.sender, address(this), amount);
        aToken.mint(onBehalfOf, amount);
    }

    function withdraw(address asset, uint256 amount, address to) external returns (uint256) {
        require(asset == address(usdt));
        if (amount == type(uint256).max) amount = aToken.balanceOf(msg.sender);
        aToken.burn(msg.sender, amount);
        usdt.transfer(to, amount);
        return amount;
    }
}
