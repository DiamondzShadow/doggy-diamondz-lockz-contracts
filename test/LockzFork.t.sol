// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test, console2} from "forge-std/Test.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {LockzFactory} from "../src/LockzFactory.sol";
import {PositionLock} from "../src/PositionLock.sol";

interface IV4PM {
    function getPositionLiquidity(uint256 tokenId) external view returns (uint128);
}

interface IV3PM {
    function positions(uint256 tokenId)
        external
        view
        returns (uint96, address, address, address, int24, int24, int24, uint128, uint256, uint256, uint128, uint128);
}

/// Locks our real launch positions on forks of the live chains: Arbitrum v4 #247910, Base Aero #7456382,
/// Robinhood Chain v4 #4473572. Each is held by that chain's Safe (impersonated here).
contract LockzForkTest is Test {
    struct Case {
        string rpcVar;
        address pm;
        uint256 tokenId;
        address safe;
        uint8 kind; // 1 v4, 2 v3/Slipstream
        address usd; // fee token to watch
    }

    function _run(Case memory c) internal {
        vm.createSelectFork(vm.envString(c.rpcVar));
        LockzFactory f = new LockzFactory(address(this), address(0x7EA5), 0.01 ether, 50);
        f.setPositionManager(c.pm, c.kind);
        f.setFeeExempt(c.safe, true);
        uint64 unlock = uint64(block.timestamp + 365 days);
        uint128 liqBefore = _liq(c);
        assertGt(liqBefore, 0, "position has liquidity");

        vm.startPrank(c.safe);
        IERC721(c.pm).approve(address(f), c.tokenId);
        PositionLock l = PositionLock(f.createPositionLock(c.pm, c.tokenId, c.safe, unlock));
        assertEq(IERC721(c.pm).ownerOf(c.tokenId), address(l), "lock holds the position");
        assertTrue(f.isLock(address(l)), "registered");

        uint256 usdBefore = IERC20(c.usd).balanceOf(c.safe);
        l.collectFees(c.safe);
        console2.log(c.rpcVar, "fees collected (USD token units):", IERC20(c.usd).balanceOf(c.safe) - usdBefore);
        assertEq(_liq(c), liqBefore, "collecting fees never touches liquidity");

        vm.expectRevert(PositionLock.ZeroAddress.selector);
        l.collectFees(address(l)); // fees can't be sent into the lock itself

        vm.expectRevert(abi.encodeWithSelector(PositionLock.StillLocked.selector, unlock));
        l.withdraw(c.safe);
        vm.stopPrank();

        // nobody else can touch it: not the factory admin (this test contract), not a stranger
        vm.expectRevert();
        l.collectFees(address(this));
        vm.prank(address(0xBAD));
        vm.expectRevert();
        l.withdraw(address(0xBAD));

        vm.warp(unlock);
        vm.prank(c.safe);
        l.withdraw(c.safe);
        assertEq(IERC721(c.pm).ownerOf(c.tokenId), c.safe, "back to the Safe after unlock");
        assertEq(_liq(c), liqBefore, "liquidity intact");
    }

    function _liq(Case memory c) internal view returns (uint128 l) {
        if (c.kind == 1) return IV4PM(c.pm).getPositionLiquidity(c.tokenId);
        (,,,,,,, l,,,,) = IV3PM(c.pm).positions(c.tokenId);
    }

    function test_arbitrum_v4() public {
        _run(Case("ARB_RPC", 0xd88F38F930b7952f2DB2432Cb002E7abbF3dD869, 247910, 0x18b2b2ce7d05Bfe0883Ff874ba0C536A89D07363, 1, 0xaf88d065e77c8cC2239327C5EDb3A432268e5831));
    }

    function test_base_aero() public {
        _run(Case("BASE_RPC", 0x4857DB576eE0e45F10525eC59527BfD10beeC60b, 7456382, 0xA7A09aF8a58E248a33a7f43deC7f1983ba82921E, 2, 0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913));
    }

    function test_robinhood_v4() public {
        _run(Case("RH_RPC", 0x58daec3116aae6D93017bAAea7749052E8a04fA7, 4473572, 0x6A9edB61177cD3fEc4D7Ff4FA096527C6f168f35, 1, 0x5fc5360D0400a0Fd4f2af552ADD042D716F1d168));
    }
}
