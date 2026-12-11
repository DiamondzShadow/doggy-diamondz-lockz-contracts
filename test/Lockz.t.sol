// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {LockzFactory} from "../src/LockzFactory.sol";
import {TokenLock} from "../src/TokenLock.sol";
import {PositionLock} from "../src/PositionLock.sol";

contract MockToken is ERC20 {
    constructor() ERC20("Mock", "MOCK") {
        _mint(msg.sender, 1e30);
    }
}

/// 1% transfer tax, to check fee-on-transfer tokens are refused.
contract TaxToken is ERC20 {
    constructor() ERC20("Tax", "TAX") {
        _mint(msg.sender, 1e30);
    }

    function _update(address from, address to, uint256 v) internal override {
        if (from != address(0) && to != address(0)) {
            super._update(from, address(0xdead), v / 100);
            v -= v / 100;
        }
        super._update(from, to, v);
    }
}

contract LockzTest is Test {
    LockzFactory f;
    MockToken t;
    address admin = address(0xA11CE);
    address treasury = address(0x7EA5);
    address user = address(0xB0B);
    address bene = address(0xBE4E);
    uint256 constant FLAT = 0.01 ether;

    function setUp() public {
        f = new LockzFactory(admin, treasury, FLAT, 50); // 0.5%
        t = new MockToken();
        t.transfer(user, 1e27);
        vm.deal(user, 10 ether);
        vm.prank(user);
        t.approve(address(f), type(uint256).max);
    }

    function _timeLock(uint256 amount, uint64 unlock) internal returns (TokenLock) {
        vm.prank(user);
        return TokenLock(payable(f.createTokenLock{value: FLAT}(address(t), amount, bene, unlock, 0, 0, 200)));
    }

    function test_timeLock_releasesOnlyAtUnlock_andTakesFees() public {
        uint64 unlock = uint64(block.timestamp + 365 days);
        uint256 tBefore = treasury.balance;
        TokenLock l = _timeLock(1_000e18, unlock);
        assertEq(t.balanceOf(address(l)), 995e18, "net of 0.5%");
        assertEq(t.balanceOf(treasury), 5e18, "token fee");
        assertEq(treasury.balance - tBefore, FLAT, "flat fee");
        assertEq(l.owner(), bene);

        l.release(address(t)); // anyone may call; nothing vested yet
        assertEq(t.balanceOf(bene), 0);
        vm.warp(unlock - 1);
        l.release(address(t));
        assertEq(t.balanceOf(bene), 0, "still locked one second before");
        vm.warp(unlock);
        l.release(address(t));
        assertEq(t.balanceOf(bene), 995e18, "all at unlock");
    }

    function test_vesting_cliffThenLinear() public {
        uint64 start = uint64(block.timestamp + 1 days);
        vm.prank(user);
        TokenLock l = TokenLock(payable(f.createTokenLock{value: FLAT}(address(t), 1_000e18, bene, start, 90 days, 360 days, 200)));
        vm.warp(start + 89 days);
        l.release(address(t));
        assertEq(t.balanceOf(bene), 0, "nothing before cliff");
        vm.warp(start + 180 days);
        l.release(address(t));
        assertApproxEqAbs(t.balanceOf(bene), 995e18 / 2, 1, "half at half time");
        vm.warp(start + 360 days);
        l.release(address(t));
        assertEq(t.balanceOf(bene), 995e18);
    }

    function test_feeExempt_and_wrongFee() public {
        vm.prank(user);
        vm.expectRevert(abi.encodeWithSelector(LockzFactory.WrongFee.selector, 0, FLAT));
        f.createTokenLock(address(t), 1e18, bene, uint64(block.timestamp + 1 days), 0, 0, 200);
        vm.prank(admin);
        f.setFeeExempt(user, true);
        vm.prank(user);
        TokenLock l = TokenLock(payable(f.createTokenLock(address(t), 1_000e18, bene, uint64(block.timestamp + 1 days), 0, 0, 200)));
        assertEq(t.balanceOf(address(l)), 1_000e18, "exempt: no token fee");
    }

    function test_adminOnlyFees_cappedAndNoPowerOverLocks() public {
        vm.expectRevert(abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, user, bytes32(0)));
        vm.prank(user);
        f.setFees(0, 0);
        vm.prank(admin);
        vm.expectRevert(LockzFactory.FeeTooHigh.selector);
        f.setFees(0, 201);
        TokenLock l = _timeLock(1_000e18, uint64(block.timestamp + 365 days));
        // the admin has no way in: not the owner, cannot renounce or transfer for the beneficiary
        vm.prank(admin);
        vm.expectRevert();
        l.transferOwnership(admin);
    }

    function test_renounceDisabled_and_beneficiaryCanMove() public {
        TokenLock l = _timeLock(1_000e18, uint64(block.timestamp + 365 days));
        vm.prank(bene);
        vm.expectRevert(TokenLock.RenounceDisabled.selector);
        l.renounceOwnership();
        vm.prank(bene);
        l.transferOwnership(address(0xCAFE));
        assertEq(l.owner(), bene, "two-step: not moved until accepted");
        vm.prank(address(0xCAFE));
        l.acceptOwnership();
        assertEq(l.owner(), address(0xCAFE));
        vm.prank(address(0xCAFE));
        vm.expectRevert(TokenLock.SelfOwner.selector);
        l.transferOwnership(address(l));
    }

    function test_refuses_badParams_and_taxTokens() public {
        vm.startPrank(user);
        vm.expectRevert(LockzFactory.BadParams.selector);
        f.createTokenLock{value: FLAT}(address(t), 1e18, bene, uint64(block.timestamp), 0, 0, 200); // already unlocked
        vm.expectRevert(LockzFactory.BadParams.selector);
        f.createTokenLock{value: FLAT}(address(t), 1e18, bene, uint64(block.timestamp + 1 days), 10, 5, 200); // cliff > duration
        vm.stopPrank();
        TaxToken tax = new TaxToken();
        tax.transfer(user, 1e24);
        vm.startPrank(user);
        tax.approve(address(f), type(uint256).max);
        vm.expectRevert();
        f.createTokenLock{value: FLAT}(address(tax), 1e18, bene, uint64(block.timestamp + 1 days), 0, 0, 200);
        vm.stopPrank();
    }

    function test_implementationsCannotBeInitialized() public {
        TokenLock ti = TokenLock(payable(f.tokenLockImpl()));
        PositionLock pi = PositionLock(f.positionLockImpl());
        vm.expectRevert();
        ti.initialize(user, 1, 0, 0);
        vm.expectRevert();
        pi.initialize(user, address(1), 1, 1, PositionLock.Kind.UniswapV4);
    }

    function test_noBackdating_feeCeiling_registry() public {
        vm.startPrank(user);
        // a vesting lock that started in the past (would release almost everything now) is refused
        vm.expectRevert(LockzFactory.BadParams.selector);
        f.createTokenLock{value: FLAT}(address(t), 1e18, bene, 1, 0, uint64(block.timestamp + 1), 200);
        // the caller's fee ceiling is respected
        vm.expectRevert(abi.encodeWithSelector(LockzFactory.FeeAboveMax.selector, uint16(50), uint16(49)));
        f.createTokenLock{value: FLAT}(address(t), 1e18, bene, uint64(block.timestamp + 1 days), 0, 0, 49);
        address l = f.createTokenLock{value: FLAT}(address(t), 1e18, bene, uint64(block.timestamp + 1 days), 0, 0, 50);
        vm.stopPrank();
        assertTrue(f.isLock(l), "registered");
        assertFalse(f.isLock(address(0x1234)), "unknown address is not a lock");
        assertEq(f.locksCount(), 1);
    }

    function test_positionLock_refusesUnknownManager() public {
        vm.prank(user);
        vm.expectRevert(abi.encodeWithSelector(LockzFactory.NotAccepted.selector, address(0x1234)));
        f.createPositionLock{value: FLAT}(address(0x1234), 1, user, uint64(block.timestamp + 1 days));
    }
}
