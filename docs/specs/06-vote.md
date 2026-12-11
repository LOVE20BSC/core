# Vote

Vote 管理当前治理 Round 的 Proposal 投票和加速快照。Proposal 的创建与推举由 [Submit](05-submit.md) 管理，Round 边界见 [Phase](03-phase.md#治理-round)。

## 投票和加速快照

- 票数累加到 `_voteAmountByMemberId[tokenAddress][round][memberId]`。每次调用 `vote` 时读取一次成员当前治理权，作为该批票的数量上限。检查本轮已投的票数加上本批票数。治理权随后变化时，已经投出的票数按原数结算。下一轮从零累计，按届时的治理权重新计算上限。
- Vote 按 `tokenAddress + round + memberId` 保存已计入的加速快照，同时维护其总和 `_totalVoterBoostByRound[tokenAddress][round]`。首次投票计入成员快照，再次投票仅补记当前质押高于已记值的正增量，不重复计入整份快照；未增加时不更新。
- 质押增加但没有后续投票，不更新 Vote 快照。Round 结束后成员快照与总量冻结；Mint 的 `voterBoost` 和 `totalVoterBoost` 都从 Vote 读取，不能用 Stake 的最新余额替换其中一项。
- Vote 记录每个 Proposal 收到的票数、全社区本轮实投总票数和有票 Proposal 列表。Mint 按实投总票数计算门槛与份额，首笔投票在同一交易内触发本轮激励池预留。
- 批量投票或 Executor 回调失败时，对应外层交易整体回滚。

## 读取来源

| 本合约需要的值 | 来源 |
| --- | --- |
| 当前 Round | `IPhase(PHASE_ADDRESS).currentPhase()` |
| 成员身份 | `IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId)` |
| 本轮票上限 | `IStake(STAKE_ADDRESS).govPower(tokenAddress, currentRound, memberId)` |
| 加速快照 | `IStake(STAKE_ADDRESS).validBoostShares(tokenAddress, round, memberId)` |
| 推举状态 | `ISubmit(SUBMIT_ADDRESS).isSubmitted(tokenAddress, round, proposalId)` |
| 回调目标与模式 | `ISubmit(SUBMIT_ADDRESS).proposalExecutor(tokenAddress, proposalId)` |

票上限每笔投票只读一次，不随批量长度重复读取；快照与推举状态逐笔读取。快照只在当前 Round 读取，未来 Round 由 Stake 回滚 `RoundNotStarted(requestedRound, currentRound)`，而 Vote 本身只在当前 Round 投票。

## 校验顺序

`vote` 的校验与写入顺序，任一步回滚整笔：

1. **持有权**：`IMemberNFT.ownerOf(memberId) == msg.sender`（`NotMemberOwner(memberId)`）；`memberId` 不存在时由 `ownerOf` 抛出 `ERC721NonexistentToken(memberId)`
2. **形状**：`proposalIds` 非空（`ProposalIdsEmpty()`），`voteAmounts` 与 `proposalIds` 等长（`ProposalVoteAmountsLengthMismatch`），`voteData` 为空数组或与 `proposalIds` 等长（`VoteDataLengthMismatch`）
3. **资格**。取当前 Round 和成员治理权，治理权为零回滚 `ZeroGovPower`。这一读数作为整批投票的上限，与 `maxVoteAmount(tokenAddress, memberId)` 使用相同来源。
4. 逐 Proposal 处理（复用第 3 步的 Round 与票上限）：
   1. **票数**：本次增量为正（`ZeroVoteAmount(tokenAddress, round, proposalId)`）
   2. **存在性与回调目标**：读 `Submit.proposalExecutor(tokenAddress, proposalId)`；未分配 ID 由 Submit 透传 `ProposalNotFound(tokenAddress, proposalId)`。返回的 `executor` / `executorMode` 复用到本笔回调，不再二次读取
   3. **推举状态**：本轮已推举（`ProposalNotSubmitted(tokenAddress, round, proposalId)`）
   4. 记录加速快照：首投记全量，后续只补正增量
   5. **额度**：先算加上本笔后的成员累计票数，超过票上限回滚（`VoteLimitExceeded(tokenAddress, round, memberId, cumulativeVoteAmount, maxVoteAmount)`，`cumulativeVoteAmount` 为加上本笔后的成员累计票数）
   6. 累加票数，维护本轮有票 Proposal、投票者集合及按 Executor 查询的索引
   7. 若该社区当轮累计票数从零变为正，调用 `MINT_ADDRESS` 对应的 Mint 预留当轮激励
   8. 发出 `VoteCast` 事件（含本次 `voteAmount`、该成员本轮后置累计 `voteAmountTotal`、该轮后置总量 `totalVoteAmount`，以及成员加速快照 `voterBoost` 与全局 `totalVoterBoost`）
   9. `Callback` 且 `executor` 非零时回调 `IProposalExecutor.onProposalVoted`，失败回滚整笔

额度按整批累计判定：同一批里先投的票数计入后投的判定基准，超过上限的那笔回滚整批。

上述回滚都发生在 `voteAmounts` 循环内，载荷携带逐笔上下文的错误因此能定位到具体 Proposal 或累计值，而不是只报一个批次级错误。

构造函数保存依赖地址，并将 `mintAddress` 固定为 `MINT_ADDRESS`。部署脚本在创建 Vote 时传入预测的 Mint 地址。Mint 部署完成后，`DeployCore` 和 `21_check.sh` 检查各依赖的代码和绑定，并核对 `Vote.MINT_ADDRESS()` 与 `Mint.VOTE_ADDRESS()` 互相指向。

## 接口

`Vote` 的业务主体为 `memberId`。`vote` 逐提案处理票数增量，并按提案模式决定是否回调。完整 ABI 见 [`IVote.sol`](../../src/interfaces/IVote.sol)。

三个分页入口分别是 `votedProposalIds`（本轮有票 Proposal）、`votedProposalIdsByMemberId`（成员本轮投过的 Proposal，票数随 id 一起返回）、`voterIdsByProposalId`（Proposal 的投票者）。按指定 id 批量取票数走 `voteAmountsByMemberIdByProposalIds`。

`votedProposalIdsByExecutor` 按 Executor 查询某社区一轮内收到过票的 Proposal，按该 Proposal 当轮首次收票的顺序排列。`votedProposalIdsByMemberIdByExecutor` 限定为指定成员投过的 Proposal，按该成员当轮首次投给各 Proposal 的顺序排列，并逐项返回成员对该 Proposal 的当轮累计票数。重复投票累加票数，每个 Proposal 在对应列表中只出现一次。

两条查询都按 Proposal 保存的 Executor 地址匹配，涵盖 `Callback` 和 `NoCallback`。`totalCount` 为匹配的 Proposal 数量，`limit = 0` 或 `offset` 越界时只返回总数。未匹配任何 Proposal 时返回空数组与总数 `0`。`reverse = true` 按对应列表的逆序分页。

`isRoundEnded(0)` 返回 `false`。投票调用者须持有 `memberId`，提案须已在当前轮推举，每笔票数须为正。`voteData[i]` 是传给 `proposalIds[i]` 的一段 `bytes`。传 `[]` 表示每个回调都收到 `0x`。`Callback` 提案按输入顺序收到对应数据，业务解析由 Executor 完成。批量大小由区块 Gas 决定，调用方可分批提交。

## 事件与错误

事件与错误定义见 [`IVote.sol`](../../src/interfaces/IVote.sol)。

`VoteCast` 的载荷分三组：本次增量 `voteAmount`；票数后置锚点 `voteAmountTotal`（该成员本轮累计，等于 `voteAmountByMemberId`）与 `totalVoteAmount`（该轮总量，等于 `totalVoteAmount`）；加速快照 `voterBoost`（成员本轮已记值）与 `totalVoterBoost`（本轮合计）。两个票数锚点让单条日志即可对账，无需重放整轮投票。

| 错误 | 触发条件 |
| --- | --- |
| `NotMemberOwner(uint256 memberId)` | `ownerOf(memberId) != msg.sender`；`memberId` 不存在时由 MemberNFT 回滚 `ERC721NonexistentToken` |
| `ZeroGovPower` | 成员当前治理权为零 |
| `ProposalIdsEmpty()` | `proposalIds` 为空 |
| `ProposalVoteAmountsLengthMismatch(uint256 proposalIdsLength, uint256 voteAmountsLength)` | `voteAmounts` 与 `proposalIds` 不等长 |
| `VoteDataLengthMismatch` | `voteData` 非空且与 `proposalIds` 不等长 |
| `ProposalNotSubmitted(address tokenAddress, uint256 round, uint256 proposalId)` | 该 Proposal 已分配但本轮未推举 |
| `ZeroVoteAmount(address tokenAddress, uint256 round, uint256 proposalId)` | 该笔票数为零 |
| `VoteLimitExceeded(address tokenAddress, uint256 round, uint256 memberId, uint256 cumulativeVoteAmount, uint256 maxVoteAmount)` | 成员本轮累计票数超过票上限；`cumulativeVoteAmount` 为加上该笔后的累计值 |

未提交 Proposal、票数超额、零票、批次长度不合法或回调失败时，整笔投票回滚。

### 透传来源

| 来源 | 可能出现的 selector | 说明 |
| --- | --- | --- |
| `ISubmit.proposalExecutor` | `ProposalNotFound(address,uint256)` | 每笔投票的存在性读取；Vote 不重复声明 |
| `IMemberNFT.ownerOf` | `ERC721NonexistentToken(uint256)` | `onlyMemberOwner`；`memberId` 不存在时先于 `NotMemberOwner` |
| `IProposalExecutor.onProposalVoted` | 任意 revert data | 第三方回调；失败整笔回滚 |
| `IStake.govPower`、`validBoostShares` | 依赖自身错误 | 传当前轮，正常路径不触发；异常读取按 [`error-standards.md`](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/error-standards.md) 的「七、外部调用」冒泡 |

## Executor 回调

回调接口见 [`IProposalExecutor.sol`](../../src/interfaces/IProposalExecutor.sol)。

`voteAmount` 是本次增量。回调收到该提案对应的一段 `bytes`，由 Executor 解释。`Callback` 模式即使数据为 `0x` 也调用。Vote 先写入投票状态，再调用 Executor，失败则一并回滚。

每次调用 `vote` 都按该调用开始时读取的治理权限制本轮累计票数。回调期间再调用 `vote` 时也会重新读取，已记录的票数会计入累计值。

Mint 的 `voterBoost` / `totalVoterBoost` 直接取 Vote 的同名冻结快照。验收见 [Core 验收](09-testing.md)。
