// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Clones} from "@openzeppelin/contracts/proxy/Clones.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {Address} from "@openzeppelin/contracts/utils/Address.sol";
import {TokenLock} from "./TokenLock.sol";
import {PositionLock} from "./PositionLock.sol";

interface IV4PositionManagerView {
    struct PoolKey {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }

    function getPoolAndPositionInfo(uint256 tokenId) external view returns (PoolKey memory, uint256 info);
    function getPositionLiquidity(uint256 tokenId) external view returns (uint128);
}

interface IV3PositionManagerView {
    function positions(uint256 tokenId)
        external
        view
        returns (uint96, address, address, address, int24, int24, int24, uint128, uint256, uint256, uint128, uint128);
}

/// @title Doggy Diamondz Lockz — factory
/// @notice Creates one clone per lock (OpenZeppelin Clones) and takes the fee. The admin (the treasury Safe) can only
///         change fees, the fee recipient, fee exemptions and which position managers are accepted. It has no power
///         over any lock once created: locks are separate contracts with no admin.
contract LockzFactory is AccessControl, ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint16 public constant MAX_TOKEN_FEE_BPS = 200; // 2% hard cap

    address public immutable tokenLockImpl;
    address public immutable positionLockImpl;

    address public treasury;
    uint256 public flatFee; // native coin, per lock
    uint16 public tokenFeeBps; // share of locked tokens
    mapping(address => bool) public feeExempt;
    /// @notice Accepted position managers and how each collects fees (0 = not accepted, 1 = v4, 2 = v3/Slipstream).
    mapping(address => uint8) public positionManagerKind;

    address[] public allLocks;
    /// @notice True only for locks this factory created. The verify page must check this.
    mapping(address => bool) public isLock;

    event TokenLockCreated(
        address indexed lock, address indexed token, address indexed beneficiary, uint256 amount, uint64 start, uint64 cliff, uint64 duration, uint256 tokenFee
    );
    event PositionLockCreated(
        address indexed lock, address indexed positionManager, uint256 indexed tokenId, address owner, uint64 unlockTime
    );
    event FeesSet(uint256 flatFee, uint16 tokenFeeBps);
    event TreasurySet(address treasury);
    event FeeExemptSet(address indexed account, bool exempt);
    event PositionManagerSet(address indexed positionManager, uint8 kind);

    error WrongFee(uint256 sent, uint256 required);
    error FeeTooHigh();
    error BadParams();
    error NotAccepted(address positionManager);
    error AmountChanged(uint256 expected, uint256 received);
    error FeeAboveMax(uint16 fee, uint16 maxFeeBps);
    error EmptyPosition();
    error UncollectedBalance();
    error HookedPool(address hooks);

    constructor(address admin, address treasury_, uint256 flatFee_, uint16 tokenFeeBps_) {
        if (admin == address(0) || treasury_ == address(0)) revert BadParams();
        if (tokenFeeBps_ > MAX_TOKEN_FEE_BPS) revert FeeTooHigh();
        _grantRole(DEFAULT_ADMIN_ROLE, admin);
        tokenLockImpl = address(new TokenLock());
        positionLockImpl = address(new PositionLock());
        treasury = treasury_;
        flatFee = flatFee_;
        tokenFeeBps = tokenFeeBps_;
        emit TreasurySet(treasury_);
        emit FeesSet(flatFee_, tokenFeeBps_);
    }

    // ------------------------------------------------------------------ locks

    /// @notice Lock `amount` of `token` for `beneficiary`. Time lock: start = unlock time, cliff = duration = 0.
    ///         Vesting: nothing before start + cliff, then linear to start + duration. Pulls `amount` from the caller;
    ///         the token fee comes out of it (never more than `maxFeeBps`). Fee-on-transfer tokens are refused.
    ///         `start` can't be in the past, so a "vesting" lock can't be backdated into an already-unlocked one.
    function createTokenLock(
        address token,
        uint256 amount,
        address beneficiary,
        uint64 start,
        uint64 cliff,
        uint64 duration,
        uint16 maxFeeBps
    ) external payable nonReentrant returns (address lock) {
        if (token == address(0) || beneficiary == address(0) || amount == 0 || cliff > duration) revert BadParams();
        if (start <= block.timestamp) revert BadParams();
        bool exempt = feeExempt[msg.sender];
        if (!exempt && tokenFeeBps > maxFeeBps) revert FeeAboveMax(tokenFeeBps, maxFeeBps);
        _takeFlatFee(exempt);

        uint256 fee = exempt ? 0 : (amount * tokenFeeBps) / 10_000;
        uint256 net = amount - fee;
        lock = Clones.clone(tokenLockImpl);
        TokenLock(payable(lock)).initialize(beneficiary, start, duration, cliff);
        allLocks.push(lock);
        isLock[lock] = true;

        IERC20 t = IERC20(token);
        uint256 before = t.balanceOf(lock);
        t.safeTransferFrom(msg.sender, lock, net);
        if (t.balanceOf(lock) - before != net) revert AmountChanged(net, t.balanceOf(lock) - before);
        if (fee != 0) t.safeTransferFrom(msg.sender, treasury, fee);
        emit TokenLockCreated(lock, token, beneficiary, net, start, cliff, duration, fee);
    }

    /// @notice Lock a liquidity-position NFT until `unlockTime`. The caller must own it and approve this factory.
    ///         Refused: empty positions; v3/Aero positions with uncollected balances (collect first, so principal
    ///         set aside by an earlier decrease can't leave through collectFees); v4 pools with hooks (v1).
    function createPositionLock(address positionManager, uint256 tokenId, address owner, uint64 unlockTime)
        external
        payable
        nonReentrant
        returns (address lock)
    {
        uint8 k = positionManagerKind[positionManager];
        if (k == 0) revert NotAccepted(positionManager);
        if (owner == address(0) || unlockTime <= block.timestamp) revert BadParams();
        if (k == 1) {
            IV4PositionManagerView v4 = IV4PositionManagerView(positionManager);
            (IV4PositionManagerView.PoolKey memory key,) = v4.getPoolAndPositionInfo(tokenId);
            if (key.hooks != address(0)) revert HookedPool(key.hooks);
            if (v4.getPositionLiquidity(tokenId) == 0) revert EmptyPosition();
        } else {
            (,,,,,,, uint128 liq,,, uint128 owed0, uint128 owed1) = IV3PositionManagerView(positionManager).positions(tokenId);
            if (liq == 0) revert EmptyPosition();
            if (owed0 != 0 || owed1 != 0) revert UncollectedBalance();
        }
        _takeFlatFee(feeExempt[msg.sender]);

        lock = Clones.clone(positionLockImpl);
        PositionLock(lock).initialize(owner, positionManager, tokenId, unlockTime, PositionLock.Kind(k - 1));
        allLocks.push(lock);
        isLock[lock] = true;
        IERC721(positionManager).safeTransferFrom(msg.sender, lock, tokenId);
        emit PositionLockCreated(lock, positionManager, tokenId, owner, unlockTime);
    }

    function locksCount() external view returns (uint256) {
        return allLocks.length;
    }

    // ------------------------------------------------------------------ admin (fees only)

    function setFees(uint256 flatFee_, uint16 tokenFeeBps_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (tokenFeeBps_ > MAX_TOKEN_FEE_BPS) revert FeeTooHigh();
        flatFee = flatFee_;
        tokenFeeBps = tokenFeeBps_;
        emit FeesSet(flatFee_, tokenFeeBps_);
    }

    function setTreasury(address treasury_) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (treasury_ == address(0)) revert BadParams();
        treasury = treasury_;
        emit TreasurySet(treasury_);
    }

    function setFeeExempt(address account, bool exempt) external onlyRole(DEFAULT_ADMIN_ROLE) {
        feeExempt[account] = exempt;
        emit FeeExemptSet(account, exempt);
    }

    /// @param kind 0 = not accepted, 1 = Uniswap v4 PositionManager, 2 = Uniswap v3-style (incl. Aero Slipstream)
    function setPositionManager(address positionManager, uint8 kind) external onlyRole(DEFAULT_ADMIN_ROLE) {
        if (positionManager == address(0) || kind > 2) revert BadParams();
        positionManagerKind[positionManager] = kind;
        emit PositionManagerSet(positionManager, kind);
    }

    function _takeFlatFee(bool exempt) internal {
        uint256 required = exempt ? 0 : flatFee;
        if (msg.value != required) revert WrongFee(msg.value, required);
        if (required != 0) Address.sendValue(payable(treasury), required);
    }
}
