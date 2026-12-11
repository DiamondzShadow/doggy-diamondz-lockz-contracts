# Doggy Diamondz Lockz — contracts

Token, vesting and liquidity-position locks for **lockz.diamondz.one**. Every lock is its own small contract with
no admin: once created, nobody — not the creator's team, not Doggy Diamondz — can move what's inside before the
unlock date.

Built on **OpenZeppelin Contracts v5.4.0** (audited): `VestingWalletCliff`, `Clones`, `AccessControl`,
`Ownable2Step`, `ReentrancyGuard`, `ERC721Holder`, `SafeERC20`.

## Contracts

| Contract | What it is |
| --- | --- |
| `TokenLock` | OpenZeppelin `VestingWalletCliffUpgradeable`, one clone per lock. **Time lock:** everything releases at the unlock time. **Vesting:** nothing before the cliff, then linear to the end. Anyone may trigger a release; tokens only ever go to the owner. Ownership moves in two steps and can't be renounced. |
| `PositionLock` | Holds one Uniswap v4 or Uniswap v3-style (incl. Aero Slipstream) position NFT until the unlock time. While locked, the owner can **collect trading fees** (never liquidity), push the unlock time later, and sweep tokens sent to the lock by mistake. After the unlock time, the owner withdraws the position. |
| `LockzFactory` | Creates each lock as an EIP-1167 clone in the same transaction it is initialized, takes the fee, and keeps the `isLock` registry. |

## Trust model

- **Locks have no admin.** No upgrade path, no reinitializer, no general call function, no early release.
- **The factory admin** (each chain's treasury Safe) can only set the fees (token fee hard-capped at 2%), the fee
  recipient, fee exemptions, and which position managers new locks accept. It has no power over existing locks.
- **Users cap their fee:** `createTokenLock` takes `maxFeeBps`, so a fee change can't land in front of a user's lock.
- **Locks are honest at creation:**
  - Token locks must start in the future (no backdated "vesting").
  - Fee-on-transfer tokens are refused.
  - Position locks refuse empty positions.
  - v3/Aero positions with uncollected balances are refused (collect first).
  - v4 pools with hooks are refused in v1.
- **Verifying a lock:** check `factory.isLock(lock)`, then read live state from the lock: owner, unlock time,
  `releasable` and balance for token locks; `ownerOf(tokenId) == lock`, liquidity and pool for position locks.

## Tested

`forge test`: 15 tests.

- **Unit tests (9):**
  - Time lock: nothing one second before unlock, everything at unlock.
  - Vesting: nothing before the cliff, half at the halfway point, all at the end.
  - Fees are correct, and exemptions work.
  - The admin can't exceed the cap or reach locks.
  - Two-step ownership.
  - Bad parameters, backdating, fee ceiling and tax tokens are refused.
  - The implementation contracts can't be initialized.
  - The registry is correct.
- **Attack tests (3):** a v3 position-manager model reproducing the security review's findings:
  - Principal set aside before locking is refused.
  - Empty positions are refused.
  - Fee collection pays only fees and leaves liquidity untouched.
  - The lock can't collect to itself.
  - Only the owner can sweep.
- **Fork tests (3):** lock the real SDM launch positions on Arbitrum (Uniswap v4), Base (Aero) and Robinhood Chain
  (Uniswap v4). Each test checks:
  - Fees are collected, and liquidity is unchanged.
  - Early withdrawal is refused.
  - The factory admin and strangers are refused.
  - The position returns to its owner after unlock.

  Set `ARB_RPC`, `BASE_RPC` and `RH_RPC`.

```sh
git clone --recurse-submodules https://github.com/DiamondzShadow/doggy-diamondz-lockz-contracts
cd doggy-diamondz-lockz-contracts
forge test --no-match-contract LockzForkTest
```

## Deployments

All source-verified (Arbiscan, Basescan, Sourcify for Robinhood Chain). Admin = the chain's treasury Safe; the
deployer's admin role was renounced in the deploy transaction batch. Fees: 0.017 native ETH flat + 0.5% of locked tokens.

| Chain | LockzFactory | TokenLock implementation | PositionLock implementation | Admin Safe |
| --- | --- | --- | --- | --- |
| Arbitrum One | `0x492ECCaD3FA51d0B0725A25F0DD8d26535d61455` | `0x91A50ef7C88e0deC5B7e6e998F76d1eea5fAd1bC` | `0xA675C7c45dfE293b2611C6E408f1B10b21b6FBfC` | `0x18b2b2ce7d05Bfe0883Ff874ba0C536A89D07363` |
| Base | `0xFbb438B8a4a71974F1177c9c07EAB1e9dFB2cC48` | `0xC60293093264E328881413994b1f8209163dD8A9` | `0xeB98d08f54754cB73e9381E78Bd829687fD4B5Fc` | `0xA7A09aF8a58E248a33a7f43deC7f1983ba82921E` |
| Robinhood Chain | `0x93422F7443213F5551EB09475F50a1138c565891` | `0x7Be4016a97344197314963Ce94885B91eB3A27Fb` | `0x6aE9346F2Cb848d23532F860D3cDabe1E77B1964` | `0x6A9edB61177cD3fEc4D7Ff4FA096527C6f168f35` |

Accepted position managers:

| Chain | Accepted |
| --- | --- |
| Arbitrum | Uniswap v4 `0xd88F38F930b7952f2DB2432Cb002E7abbF3dD869`<br>Uniswap v3 `0xC36442b4a4522E871399CD717aBDD847Ab11FE88` |
| Base | Uniswap v4 `0x7C5f5A4bBd8fD63184577525326123B519429bDc`<br>Aero Slipstream `0x4857DB576eE0e45F10525eC59527BfD10beeC60b`<br>Uniswap v3 `0x03a520b32C04BF3bEEf7BEb72E919cf822Ed34f1` |
| Robinhood Chain | Uniswap v4 `0x58daec3116aae6D93017bAAea7749052E8a04fA7` |

## Audit status

The code has had an internal security review, and its findings are fixed and covered by tests. An independent
audit is planned before locks from outside projects are accepted.

## License

MIT
