// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {LockzFactory} from "../src/LockzFactory.sol";

/// Deploys LockzFactory on one chain from the deployer, configures it, then hands the admin role to that chain's Safe
/// and drops the deployer's. Run per chain:
///   forge script script/Deploy.s.sol --sig "run(string)" arbitrum --rpc-url $ARB_RPC --account sdm-deployer --broadcast
contract Deploy is Script {
    address constant DEPLOYER = 0xC5D133296E17BA25DF0409a6C31607bf3B78e3e3;
    uint256 constant FLAT_FEE = 0.017 ether; // about $25 at $1,460 ETH
    uint16 constant TOKEN_FEE_BPS = 50; // 0.5%

    struct Net {
        address safe;
        address[] v4; // Uniswap v4 PositionManagers
        address[] v3; // Uniswap v3-style NonfungiblePositionManagers (incl. Aero Slipstream)
    }

    function net(string memory name) internal pure returns (Net memory c) {
        bytes32 n = keccak256(bytes(name));
        if (n == keccak256("arbitrum")) {
            c.safe = 0x18b2b2ce7d05Bfe0883Ff874ba0C536A89D07363;
            c.v4 = new address[](1);
            c.v4[0] = 0xd88F38F930b7952f2DB2432Cb002E7abbF3dD869; // Uniswap v4 Positions NFT
            c.v3 = new address[](1);
            c.v3[0] = 0xC36442b4a4522E871399CD717aBDD847Ab11FE88; // Uniswap V3 Positions NFT-V1
        } else if (n == keccak256("base")) {
            c.safe = 0xA7A09aF8a58E248a33a7f43deC7f1983ba82921E;
            c.v4 = new address[](1);
            c.v4[0] = 0x7C5f5A4bBd8fD63184577525326123B519429bDc; // Uniswap v4 Positions NFT
            c.v3 = new address[](2);
            c.v3[0] = 0x4857DB576eE0e45F10525eC59527BfD10beeC60b; // Slipstream V3 Deposit (Aero)
            c.v3[1] = 0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1; // Uniswap V3 Positions NFT-V1
        } else if (n == keccak256("robinhood")) {
            c.safe = 0x6A9edB61177cD3fEc4D7Ff4FA096527C6f168f35;
            c.v4 = new address[](1);
            c.v4[0] = 0x58daec3116aae6D93017bAAea7749052E8a04fA7; // Uniswap v4 Positions NFT
            c.v3 = new address[](0);
        } else {
            revert("unknown network");
        }
    }

    function run(string memory name) external {
        Net memory c = net(name);
        vm.startBroadcast(DEPLOYER);
        LockzFactory f = new LockzFactory(DEPLOYER, c.safe, FLAT_FEE, TOKEN_FEE_BPS);
        for (uint256 i; i < c.v4.length; i++) f.setPositionManager(c.v4[i], 1);
        for (uint256 i; i < c.v3.length; i++) f.setPositionManager(c.v3[i], 2);
        f.setFeeExempt(c.safe, true);
        f.setFeeExempt(DEPLOYER, true);
        f.grantRole(f.DEFAULT_ADMIN_ROLE(), c.safe);
        f.renounceRole(f.DEFAULT_ADMIN_ROLE(), DEPLOYER);
        vm.stopBroadcast();
        require(f.hasRole(f.DEFAULT_ADMIN_ROLE(), c.safe) && !f.hasRole(f.DEFAULT_ADMIN_ROLE(), DEPLOYER), "admin handover");
        console2.log("LockzFactory", name, address(f));
        console2.log("  TokenLock impl", f.tokenLockImpl());
        console2.log("  PositionLock impl", f.positionLockImpl());
    }
}
