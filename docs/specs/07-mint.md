# Mint

Mint 在首票时预留激励额度，并在治理轮结束后按投票及提案规则铸造激励或取消未使用预留。这里的“激励”是协议按公开规则形成的代币额度，不是由个人授予。

## 额度账本

对每个社区 Token，Mint 维护累计预留、累计已铸造和累计已取消额度：

```text
reservedAvailable = totalRewardReserved - totalRewardMinted - totalRewardCancelled
rewardAvailable = MAX_SUPPLY - totalSupply - reservedAvailable
```

`reservedAvailable` 是已经承诺但尚未铸造或取消的额度，不能再次预留。成功铸造时，未结预留减少，当前供应等额增加，因此已铸造额度不会重新成为可用额度。只有取消的未使用预留会从账本释放并重新可用。Token 可销毁自己的余额，当前供应下降后会重新产生可用额度；故 `MAX_SUPPLY` 限制当前供应而非累计历史铸造量。

## 首票预留

Vote 在某社区某治理轮第一次出现正数投票时调用 Mint。Mint 仅接受绑定的 Vote 调用；Token 必须已由 Launch 登记，轮次必须是非零当前 Phase。预留一次后，该轮池值固定，即使两池因向下取整为零，也不重新计算。

按预留时可用额度分别计算：

```text
govPool = floor(rewardAvailable * ROUND_REWARD_GOV_RATIO / 1e18)
proposalPool = floor(rewardAvailable * ROUND_REWARD_PROPOSAL_RATIO / 1e18)
totalRewardReserved += govPool + proposalPool
```

两比例均用 `1e18` 精度，非负且两者之和不得超过 `1e18`。无正数投票的轮次不预留激励。

## 治理激励

治理轮结束后，成员身份当前持有人可为该成员铸造该社区该轮的治理激励并指定非零接收地址。成员每轮只能成功铸造一次；成员必须在该轮有正数投票，且治理池及计算结果须非零。

治理池固定分为两部分，向下取整的半数归投票池，余数归加速池：

```text
votePool = floor(govPool / 2)
boostPool = govPool - votePool
voteIncentive = floor(votePool * memberVoteAmount / totalVoteAmount)
boostIncentive = totalVoterBoost == 0
    ? 0
    : floor(boostPool * memberVoterBoost / totalVoterBoost)
```

投票票数取 Vote 该轮记录；加速份额及总量取 Vote 冻结快照，不使用轮末 Stake 余额替代。两部分分别计算，取整余数不在投票者之间重新分配。

治理激励经 Token 合约实际新铸给指定接收地址。实际铸造额累加到成员 Launch credit；若该社区已达最大子币发射次数，则不再累积新 credit，既有未转换 credit 保留。Launch credit 达阈值后可转换为整数发射次数，规则见 [Launch](08-launch.md)。

## 提案激励

提案得票大于零且达到 `minimumVotes` 时达标。理论份额 `proposalIncentive` 以该轮全部实投票数为分母。总票数为零时，份额为零。

```text
minimumVotes = ceil(totalVoteAmount * PROPOSAL_REWARD_MIN_VOTE_RATIO / 1e18)
proposalIncentive = floor(proposalPool * proposalVoteAmount / totalVoteAmount)
```

治理轮结束后，只有创建时绑定的 Executor 可为达标提案铸造激励，接收地址须非零。提案池为空或份额取整为零时不能铸造。每项提案每轮最多铸造一次，Core 不设铸造期限。提案激励不增加 Launch credit。

## 取消未使用预留

取消须满足 Token 已登记且治理轮已结束。取消金额计入 `totalRewardCancelled`，等额恢复 `rewardAvailable`。重复取消幂等。

治理池非零且该轮加速权快照总量为零时，任何人可调用 `cancelUnusedBoostReward` 取消治理池中的加速部分。

`cancelProposalReward` 取消成功时释放该项理论份额，记为 `Cancelled` 并发出 `ProposalRewardCancelled`。各项独立向下取整，尾差继续预留。每社区每轮最多推举 200 项提案，尾差最多为 199 个最小代币单位。

## 提案结算查询

`proposalRewardSettlement` 按社区、轮次和提案返回金额及 `ProposalRewardStatus`。投票期间的理论份额随票数变化。

| 状态及条件 | 查询金额 | 轮次结束后调用 `cancelProposalReward` |
| --- | --- | --- |
| `Unsettled`，有票但未达标 | 零 | 任何人可取消，即使理论份额为零 |
| `Unsettled`，达标且理论份额为正 | 理论份额 | 仅限 Submit 记录的 Executor，其他调用者回滚 `NotProposalExecutor` |
| `Unsettled`，零票或达标但理论份额为零 | 零 | 直接返回，保留原状态 |
| `Minted` | 已铸造的理论份额 | 回滚 `ProposalRewardAlreadyMinted` |
| `Cancelled` | 已释放的理论份额，可为零 | 直接返回，避免重复释放 |

`isProposalIdWithReward` 只判断得票是否达标。仅 `Unsettled` 且查询金额为正的提案可在轮次结束后铸造。已取消项再次请求铸造时回滚 `ProposalRewardAlreadyCancelled`。

## 查询、批量与原子性

Mint 提供轮次池、累计账本、可用额度、成员 Launch credit 及激励结算预览查询，具体 ABI 见 [`IMint.sol`](../../src/interfaces/IMint.sol)。预览值按当前链上状态计算，实际铸造金额以交易执行时的链上状态为准。

`mintGovRewards` 按输入轮次顺序处理多个治理轮；批次须由成员身份当前所有者调用，任一轮失败则整批回滚。激励铸造与由此产生的 Launch credit/发射次数变更必须原子完成。
