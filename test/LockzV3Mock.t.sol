// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {LockzFactory} from "../src/LockzFactory.sol";
import {PositionLock, IV3PositionManager} from "../src/PositionLock.sol";

contract Tok is ERC20 {
    constructor() ERC20("T", "T") {
        _mint(msg.sender, 1e30);
    }
}

/// Minimal Uniswap-v3 NonfungiblePositionManager model: decreaseLiquidity moves principal into tokensOwed and
/// collect pays out tokensOwed — the behavior the security review used to show a "hollow" lock.
contract MockNPM is ERC721 {
    Tok public t0;

    struct P {
        uint128 liq;
        uint128 owed;
    }

    mapping(uint256 => P) public pos;

    constructor(Tok t) ERC721("NPM", "NPM") {
        t0 = t;
    }

    function mint(address to, uint256 id, uint128 liq) external {
        _mint(to, id);
        pos[id].liq = liq;
    }

    function decreaseLiquidity(uint256 id, uint128 l) external {
        require(_isAuthorized(ownerOf(id), msg.sender, id), "auth");
        pos[id].liq -= l;
        pos[id].owed += l;
    }

    function addFees(uint256 id, uint128 a) external {
        pos[id].owed += a;
    }

    function positions(uint256 id)
        external
        view
        returns (uint96, address, address, address, int24, int24, int24, uint128, uint256, uint256, uint128, uint128)
    {
        P memory p = pos[id];
        return (0, address(0), address(t0), address(0), 0, 0, 0, p.liq, 0, 0, p.owed, 0);
    }

    function collect(IV3PositionManager.CollectParams calldata p) external payable returns (uint256, uint256) {
        require(_isAuthorized(ownerOf(p.tokenId), msg.sender, p.tokenId), "auth");
        uint128 a = pos[p.tokenId].owed;
        pos[p.tokenId].owed = 0;
        t0.transfer(p.recipient, a);
        return (a, 0);
    }
}

/// The security review's attacks, now refused.
contract LockzV3MockTest is Test {
    LockzFactory f;
    Tok t;
    MockNPM npm;
    address admin = address(0xA11CE);
    address user = address(0xB0B);

    function setUp() public {
        f = new LockzFactory(admin, address(0x7EA5), 0, 0);
        t = new Tok();
        npm = new MockNPM(t);
        t.transfer(address(npm), 1e27);
        vm.prank(admin);
        f.setPositionManager(address(npm), 2);
    }

    function _lock(uint256 id) internal returns (PositionLock) {
        npm.approve(address(f), id);
        return PositionLock(f.createPositionLock(address(npm), id, user, uint64(block.timestamp + 365 days)));
    }

    function test_refuses_principalSetAsideBeforeLocking() public {
        npm.mint(user, 7, 1e24);
        vm.startPrank(user);
        npm.decreaseLiquidity(7, 1e24 - 1); // principal moved into tokensOwed, not collected
        npm.approve(address(f), 7);
        vm.expectRevert(LockzFactory.UncollectedBalance.selector);
        f.createPositionLock(address(npm), 7, user, uint64(block.timestamp + 365 days));
        vm.stopPrank();
    }

    function test_refuses_emptyPosition() public {
        npm.mint(user, 9, 0);
        vm.startPrank(user);
        npm.approve(address(f), 9);
        vm.expectRevert(LockzFactory.EmptyPosition.selector);
        f.createPositionLock(address(npm), 9, user, uint64(block.timestamp + 1 days));
        vm.stopPrank();
    }

    function test_feesOnly_noCollectToSelf_sweepStrays() public {
        npm.mint(user, 8, 5e18);
        vm.startPrank(user);
        PositionLock l = _lock(8);
        vm.stopPrank();
        npm.addFees(8, 3e18); // trading fees accrue while locked

        vm.startPrank(user);
        vm.expectRevert(PositionLock.ZeroAddress.selector);
        l.collectFees(address(l));
        uint256 b = t.balanceOf(user);
        l.collectFees(user);
        assertEq(t.balanceOf(user) - b, 3e18, "only the fees");
        (,,,,,,, uint128 liq,,,,) = npm.positions(8);
        assertEq(liq, 5e18, "liquidity untouched");
        vm.stopPrank();

        // tokens sent to the lock by mistake can be swept out by the owner, nobody else
        t.transfer(address(l), 1e18);
        vm.prank(address(0xBAD));
        vm.expectRevert();
        l.sweep(IERC20(address(t)), address(0xBAD));
        vm.prank(user);
        l.sweep(IERC20(address(t)), user);
        assertEq(t.balanceOf(address(l)), 0);
        assertEq(npm.ownerOf(8), address(l), "position still locked");
    }
}
