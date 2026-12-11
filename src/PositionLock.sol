// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Initializable} from "@openzeppelin/contracts-upgradeable/proxy/utils/Initializable.sol";
import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";
import {ReentrancyGuardUpgradeable} from "@openzeppelin/contracts-upgradeable/utils/ReentrancyGuardUpgradeable.sol";
import {ERC721HolderUpgradeable} from "@openzeppelin/contracts-upgradeable/token/ERC721/utils/ERC721HolderUpgradeable.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @dev Uniswap v4 PositionManager (v4-periphery), the parts used here.
interface IV4PositionManager {
    struct PoolKey {
        address currency0;
        address currency1;
        uint24 fee;
        int24 tickSpacing;
        address hooks;
    }

    function getPoolAndPositionInfo(uint256 tokenId) external view returns (PoolKey memory, uint256 info);
    function modifyLiquidities(bytes calldata unlockData, uint256 deadline) external payable;
}

/// @dev Uniswap v3-style NonfungiblePositionManager (Aero Slipstream uses the same `collect`).
interface IV3PositionManager {
    struct CollectParams {
        uint256 tokenId;
        address recipient;
        uint128 amount0Max;
        uint128 amount1Max;
    }

    function collect(CollectParams calldata params) external payable returns (uint256 amount0, uint256 amount1);
}

/// @title Doggy Diamondz Lockz — liquidity position lock
/// @notice One clone per lock. Holds one liquidity-position NFT until `unlockTime`. While locked, the owner can only
///         collect the position's trading fees (liquidity is never touched) and push `unlockTime` later. After
///         `unlockTime` the owner can withdraw the NFT. There is no admin: nobody else can move the position, ever.
///         Built only from OpenZeppelin audited parts (Initializable, Ownable2Step, ReentrancyGuard, ERC721Holder).
contract PositionLock is Initializable, Ownable2StepUpgradeable, ReentrancyGuardUpgradeable, ERC721HolderUpgradeable {
    using SafeERC20 for IERC20;
    /// @notice Position manager flavor: how fees are collected.
    enum Kind {
        UniswapV4,
        UniswapV3 // also Aero Slipstream
    }

    // Uniswap v4-periphery Actions
    uint8 internal constant DECREASE_LIQUIDITY = 0x01;
    uint8 internal constant TAKE_PAIR = 0x11;

    address public positionManager;
    uint256 public tokenId;
    uint64 public unlockTime;
    Kind public kind;
    bool public withdrawn;

    event FeesCollected(address indexed to);
    event LockExtended(uint64 oldUnlockTime, uint64 newUnlockTime);
    event Withdrawn(address indexed to);

    error StillLocked(uint64 unlockTime);
    error NotLater(uint64 current, uint64 proposed);
    error AlreadyWithdrawn();
    error RenounceDisabled();
    error ZeroAddress();

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    /// @dev Called by the factory right after cloning; the factory then transfers the NFT in.
    function initialize(address owner_, address positionManager_, uint256 tokenId_, uint64 unlockTime_, Kind kind_)
        external
        initializer
    {
        if (owner_ == address(0) || positionManager_ == address(0)) revert ZeroAddress();
        __Ownable_init(owner_);
        __Ownable2Step_init();
        __ReentrancyGuard_init();
        __ERC721Holder_init();
        positionManager = positionManager_;
        tokenId = tokenId_;
        unlockTime = unlockTime_;
        kind = kind_;
    }

    /// @notice Collect the position's trading fees to `to`. Never removes liquidity.
    function collectFees(address to) external onlyOwner nonReentrant {
        if (to == address(0) || to == address(this)) revert ZeroAddress();
        if (withdrawn) revert AlreadyWithdrawn();
        if (kind == Kind.UniswapV4) {
            IV4PositionManager pm = IV4PositionManager(positionManager);
            (IV4PositionManager.PoolKey memory key,) = pm.getPoolAndPositionInfo(tokenId);
            bytes memory actions = abi.encodePacked(DECREASE_LIQUIDITY, TAKE_PAIR);
            bytes[] memory params = new bytes[](2);
            // Decrease by 0 liquidity: settles accrued fees only.
            params[0] = abi.encode(tokenId, uint256(0), uint128(0), uint128(0), bytes(""));
            params[1] = abi.encode(key.currency0, key.currency1, to);
            pm.modifyLiquidities(abi.encode(actions, params), block.timestamp);
        } else {
            IV3PositionManager(positionManager).collect(
                IV3PositionManager.CollectParams(tokenId, to, type(uint128).max, type(uint128).max)
            );
        }
        emit FeesCollected(to);
    }

    /// @notice Send ERC20s that ended up in this contract (e.g. sent here by mistake) to `to`. A position lock never
    ///         holds ERC20 principal: the liquidity lives in the position, which only {withdraw} can move.
    function sweep(IERC20 token, address to) external onlyOwner nonReentrant {
        if (to == address(0) || to == address(this)) revert ZeroAddress();
        token.safeTransfer(to, token.balanceOf(address(this)));
    }

    /// @notice Push the unlock time later (never earlier).
    function extendLock(uint64 newUnlockTime) external onlyOwner {
        if (newUnlockTime <= unlockTime) revert NotLater(unlockTime, newUnlockTime);
        emit LockExtended(unlockTime, newUnlockTime);
        unlockTime = newUnlockTime;
    }

    /// @notice After the unlock time, send the position NFT to `to`.
    function withdraw(address to) external onlyOwner nonReentrant {
        if (to == address(0)) revert ZeroAddress();
        if (withdrawn) revert AlreadyWithdrawn();
        if (block.timestamp < unlockTime) revert StillLocked(unlockTime);
        withdrawn = true;
        IERC721(positionManager).safeTransferFrom(address(this), to, tokenId);
        emit Withdrawn(to);
    }

    /// @dev Disabled: a renounced lock could never be withdrawn.
    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }
}
