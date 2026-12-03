# Submit 创建轮查询量测对账

本记录对应合约开发规范 §4.3 第 6 项的“先量后加”，基线为
`644aaebf857a0ab5c618a1874853993566f7e4c2`。

## 结论

`proposalCreatedRound(tokenAddress, proposalId)` 的冷读为
`4,969 gas`。旧组合读 `proposalInfosByProposalIds` 与
`Phase.phaseAtBlock` 合计 `34,136 gas`，新入口省去 `29,167 gas`，
降幅为 `85.44%`。每创建一个 Proposal 新增一个 32 字节存储字，
完整 `submitNewProposal` callee gas 增加 `22,249 gas`。

因此该入口不是几十 gas 级的轻微字段拆分，读侧节省与写侧新增处于同一量级。

## 共同口径

- 样例使用 `test/Submit.t.sol` 的 `SubmitTest` fixture，真实 `Phase`，
  `MockStake` 与 `MockMemberNFT`，NoCallback EOA，`tokenAddress = 0xBEEF`，
  `proposalId = 1`，标题为 `Created round`，Round 为 `1`。
- 工具版本为 Foundry `1.8.1`、Solc `0.8.37`，EVM 为 `osaka`，
  optimizer `true`、runs `200`，未使用 `via_ir`。
- 所有数值取 `Vm.lastFrameGas().gasTotalUsed`，边界是被调用合约完成调用的
  callee frame。数值不含测试调用方编码 calldata、断言和量测事件的开销。
- 首笔创建前冷却 `Submit`、`Phase`、`Stake`、`MemberNFT` 四个账户。
  读量测前冷却 `Submit`，组合读还冷却 `Phase`，使每个样例从独立交易的冷状态开始。

## 量测

| 调用 | Gas |
| --- | ---: |
| `proposalCreatedRound(0xBEEF, 1)` | 4,969 |
| `proposalInfosByProposalIds(0xBEEF, [1])` | 21,767 |
| `Phase.phaseAtBlock(100)` | 12,369 |
| 旧组合读合计 | 34,136 |

| NoCallback 首笔创建 | Gas |
| --- | ---: |
| HEAD `644aaeb` | 661,045 |
| 候选 | 683,294 |
| 增量 | +22,249 |

新增映射位于 storage slot 12，既有 slot 0–11 不变。样例 token 与
proposal ID 对应的映射槽为
`0xa3e5669cad75316148e745724af0b84b28eb912922fd8b7afeeec6ea5e3f642b`，
Foundry 完整 trace 显示该槽从 `0` 写为 `1`。冷 `SSTORE_SET` 占
`22,100 gas`，其余 `149 gas` 来自映射索引和新增参数路径。

## 复跑

在锁定依赖和 `foundry.toml` 下运行：

```bash
forge test --offline \
  --match-test testProposalCreatedRoundReadIsCheaperThanComposedRead \
  -vvvv
```

trace 中的 `lastFrameGas` 和 `ReadGasMeasured` 应分别给出
`683294`、`4969`、`21767`、`12369`。基线写入量可在 HEAD 的隔离副本中，
对相同 fixture 冷却四个账户后运行同一首笔创建，读取
`Submit::submitNewProposal` trace 的 `661045`。
