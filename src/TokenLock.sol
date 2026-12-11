// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {VestingWalletCliffUpgradeable} from "@openzeppelin/contracts-upgradeable/finance/VestingWalletCliffUpgradeable.sol";
import {OwnableUpgradeable} from "@openzeppelin/contracts-upgradeable/access/OwnableUpgradeable.sol";
import {Ownable2StepUpgradeable} from "@openzeppelin/contracts-upgradeable/access/Ownable2StepUpgradeable.sol";

/// @title Doggy Diamondz Lockz — token lock
/// @notice One clone per lock. OpenZeppelin's audited VestingWalletCliff, unchanged except that ownership can't be
///         renounced (that would send future releases to the zero address).
///         - Time lock: `start` = unlock time, `duration` = 0, `cliff` = 0: everything releases at `start`.
///         - Vesting:   nothing before `start + cliff`, then linear until `start + duration`.
///         Anyone may call `release(token)`; tokens only ever go to the owner (the beneficiary). Nobody, including
///         Doggy Diamondz, can release anything early: there is no admin.
///         Ownership (the beneficiary) moves in two steps (OpenZeppelin Ownable2Step) so a typo can't lose the lock.
contract TokenLock is VestingWalletCliffUpgradeable, Ownable2StepUpgradeable {
    error RenounceDisabled();
    error SelfOwner();

    /// @custom:oz-upgrades-unsafe-allow constructor
    constructor() {
        _disableInitializers();
    }

    function initialize(address beneficiary, uint64 startTimestamp, uint64 durationSeconds, uint64 cliffSeconds)
        external
        initializer
    {
        __VestingWallet_init(beneficiary, startTimestamp, durationSeconds);
        __VestingWalletCliff_init(cliffSeconds);
    }

    /// @dev Disabled: a renounced lock would release to address(0).
    function renounceOwnership() public pure override {
        revert RenounceDisabled();
    }

    /// @notice Start a two-step ownership transfer; the new owner must call {acceptOwnership}.
    function transferOwnership(address newOwner) public override(OwnableUpgradeable, Ownable2StepUpgradeable) onlyOwner {
        if (newOwner == address(this)) revert SelfOwner();
        Ownable2StepUpgradeable.transferOwnership(newOwner);
    }

    function _transferOwnership(address newOwner) internal override(OwnableUpgradeable, Ownable2StepUpgradeable) {
        Ownable2StepUpgradeable._transferOwnership(newOwner);
    }
}
