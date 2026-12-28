# Submit

Submit 保存 Proposal 及其每轮推举记录。Proposal 创建后长期存在；每个治理轮的推举关系独立记录。只有当轮已推举的 Proposal 可接受该轮投票。

## 提案

Proposal 按社区 Token 隔离，ID 在每个社区内从 1 单调递增。创建者是 MemberNFT `memberId`。创建时记录的 ID、作者、创建区块、内容和 Executor 不因后续推举而改变；创建轮作为独立元数据记录。

Proposal 正文包含非空标题、可空详情、非零 Executor、Executor 模式及创建数据。标题不得超过 256 字节，详情不得超过 1024 字节，创建数据不得超过 16 KiB。Callback 模式的 Executor 必须是合约；NoCallback 模式允许普通地址。创建后正文、Executor 和模式不可修改。

Executor 定义提案业务。它是该提案激励的唯一铸造授权地址；Callback 模式还可接收创建、推举和投票回调。显式销毁等业务可由专用 Executor 实现，不以零地址作为特殊命令。

## 创建与推举

`submitNewProposal` 在同一交易内创建 Proposal 并立即推举到当前治理轮；`submit` 只将已存在 Proposal 推举到当前轮。两种入口的末尾均须提供 `expectedRound`，并要求调用者为指定成员身份的当前 NFT 所有人。预期轮次须严格等于执行时当前治理轮，不相等时报 `RoundNotCurrent`，其中错误的 `round` 参数为传入的预期轮次。客户端须在构造交易时确定轮次，延迟交易跨轮后需重新构造。治理权按执行时当前轮读取，推举资格满足以下关系。

```text
requiredGovPower = ceil(totalGovPower * SUBMIT_MIN_RATIO / 1e18)
memberGovPower >= requiredGovPower
```

社区总治理权为零时不能推举。门槛比例由构造参数固定，取值范围为 `0 < SUBMIT_MIN_RATIO <= 1e18`。

每个成员每社区每轮最多推举一个 Proposal；每个 Proposal 每社区每轮最多被推举一次；每社区每轮最多 200 次推举。该限制作用于成功推举记录，跨轮及跨社区独立计算。新提案创建并推举会消耗同一名额。

该社区当轮第一次成功推举会调用 Phase `sync`。若 Phase 本轮已同步，调用无操作，推举仍成功；同步或 Executor 回调失败则整笔创建/推举回滚。

## Callback 语义

启用 Callback 时，`submitNewProposal` 在 Proposal 与推举状态均写入后，依次调用 `onProposalCreated` 和 `onProposalSubmitted`。`submit` 只调用 `onProposalSubmitted`。创建回调收到保存于 Proposal 的 `creationData`；每次推举回调收到本次调用提供的 `submitData`。空数据以空字节传递。NoCallback 模式不调用 Executor。

回调 ABI 见 [`IProposalExecutor.sol`](../../src/interfaces/IProposalExecutor.sol)。接口、查询和事件 ABI 见 [`ISubmit.sol`](../../src/interfaces/ISubmit.sol)。查询应保留创建顺序或推举顺序所承诺的排序；分页返回当前筛选集合及其总数，详情批量读取须保持请求 ID 的位置对应。未知 Proposal 不得用空详情掩盖。

## 原子性

创建、推举、Phase 同步及 Executor 回调属于同一笔交易。任一后续步骤失败时，不得留下已创建 Proposal、已占用名额或部分索引。
