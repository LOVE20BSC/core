# Phase

Phase 为所有 Core 社区提供共同的区块时间线。治理轮编号与 Phase 编号相同。阶段按区块推进，不因无人调用同步而暂停。

## 阶段编号与边界

构造参数为 `ORIGIN_BLOCKS`、`ORIGIN_PHASE_BLOCKS`、`TARGET_SECONDS`、`ADJUST_THRESHOLD` 和 `SYNC_OBSERVATION_LIMIT`。前三项和观测上限为正数；调整阈值使用 `1e18` 精度，范围为 `(0, 1e18]`。网络具体取值由部署配置提供。

- `block.number < ORIGIN_BLOCKS` 时，`currentPhase()` 返回 0，治理尚未开始。此时调用 `currentPhaseBlocks()` 或 `sync()` 会回滚。
- `block.number == ORIGIN_BLOCKS` 时开始 Phase 1。若阶段从区块 `B` 开始，长度为 `L`，该阶段覆盖 `[B, B + L)`，区块 `B + L` 属于下一阶段。
- 起始配置给出第一段阶段长度。`TARGET_SECONDS` 是校准目标，不用墙上时钟直接划分阶段。
- `phaseAtBlock` 返回指定区块所属的阶段。查询的区块早于 `ORIGIN_BLOCKS` 时返回 0。
- `phaseInfo(0)` 始终回滚。查询未来阶段时，按已记录的阶段长度推算起始区块与区块数。

## 同步与校准

任何地址可调用 `sync`。每个 Phase 只接受一次有效同步：首次调用记录当前区块和时间戳并尝试校准下一阶段长度；同 Phase 后续调用返回未调整结果，不追加观测、不发新同步事件。校准未发生也会消耗该 Phase 的同步机会。

校准使用距当前区块严格超过当前阶段长度的最近先前观测。实现可先检查最近 `SYNC_OBSERVATION_LIMIT` 条，再继续查询更早观测；不得仅因快速检查窗口内无记录就漏掉更早的合格观测。没有合格观测、区块差为零或时间差为零时，不调整。

设当前阶段长度为 `L`，所选观测与当前同步的区块差、时间差分别为 `elapsedBlocks`、`elapsedSeconds`：

```text
observed = floor(elapsedBlocks * TARGET_SECONDS / elapsedSeconds)
deviation = floor(abs(observed - L) * 1e18 / L)
```

仅当 `deviation > ADJUST_THRESHOLD` 时调整，等于阈值不调整。新阶段长度为 `max(1, observed)`，从下一 Phase 起生效；当前和已经开始的阶段边界不得重写。有效同步事件报告同步 Phase 的当前长度和下一 Phase 长度。事件 ABI 和观测查询见 [`IPhase.sol`](../../src/interfaces/IPhase.sol)。

## Core 治理轮

[Submit](05-submit.md) 和 [Vote](06-vote.md) 写入当前轮。[Mint](07-mint.md) 仅在当前阶段大于目标轮时结算。

客户端构造 `submitNewProposal`、`submit` 或 `vote` 交易时，将预期治理轮 `expectedRound` 作为最后一个参数。轮次校验时若与当前轮不符，合约以 `RoundNotCurrent(expectedRound, current)` 回滚。跨轮后须按新轮次重新构造交易。
