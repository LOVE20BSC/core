# Submit

提案按社区长期保存。每轮只有当轮推举的提案可以接受投票。

## 提案

每个社区的提案 ID 从 1 递增。作者身份 `memberId`、创建区块、创建轮、正文、执行器（Executor）及回调模式一经写入即固定。

标题为 1–256 字节，详情可空且最多 1024 字节，`creationData` 最多 16 KiB。执行器地址须非零。`Callback` 要求执行器为合约，`NoCallback` 也允许普通地址。销毁等业务由执行器实现，只有它能铸造该提案的激励。[提案激励](07-mint.md#提案激励)

## 创建与推举

成员身份 NFT 的当前持有人可用 `submitNewProposal` 创建并推举新提案，或用 `submit` 推举已有提案。两者均校验 [`expectedRound`](03-phase.md#core-治理轮)，按执行时的治理权判断资格。

```text
requiredGovPower = ceil(totalGovPower * SUBMIT_MIN_RATIO / 1e18)
memberGovPower >= requiredGovPower
```

社区总治理权须大于零。部署时固定 `0 < SUBMIT_MIN_RATIO <= 1e18`。

每社区每轮最多成功推举 200 次。新旧提案共用名额，每个身份最多推举一项，每项提案最多被推举一次。该社区当轮首次推举写入后调用 [Phase.sync](03-phase.md#同步与校准)，阶段已同步时可直接继续。

## Callback 语义

启用回调时，合约写入提案和推举记录后按下表调用执行器。空数据按空字节传递。

| 入口 | 回调顺序及数据 |
| --- | --- |
| `submitNewProposal` | 先用提案的 `creationData` 调用 `onProposalCreated`，再用本次 `submitData` 调用 `onProposalSubmitted` |
| `submit` | 只用本次 `submitData` 调用 `onProposalSubmitted` |

创建、推举、同步或回调任一步失败，整笔交易回滚，名额和索引一并恢复。[回调接口](../../src/interfaces/IProposalExecutor.sol)

## 查询

提案和推举记录分别按创建和推举顺序分页，返回筛选后的总数。批量详情与请求 ID 逐项对应，遇到未知 ID 时回滚。[ISubmit.sol](../../src/interfaces/ISubmit.sol)
