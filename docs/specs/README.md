# Core 规格

[协议模型](00-protocol-model.md)介绍各模块的关系。[共同规则](01-common-rules.md)规定身份权限、回调、编号与计算精度。

## 按协议流程

| 操作 | 合约与规格 |
| --- | --- |
| 创建成员身份 | [MemberNFT](02-member-nft.md) |
| 确定阶段和治理轮 | [Phase](03-phase.md) |
| 质押、计算治理权与退出 | [Stake](04-stake.md)（含 `StakeRoundHistory`、`StakeLiquidity`） |
| 创建和推举提案 | [Submit](05-submit.md) |
| 投票与记录快照 | [Vote](06-vote.md) |
| 预留与结算激励 | [Mint](07-mint.md) |
| 换算发射次数、发射子币 | [Launch / LOVE20Token](08-launch.md) |
| 按 Merkle 快照铸造空投 | [AirdropDistributor](09-airdrop-distributor.md) |

## 核对实现

- 函数、事件和错误以[合约接口](../../src/interfaces/)为准。[测试用例](../../test/)的运行方式见[仓库首页](../../README.md)。
- 网络参数与校验步骤见[部署手册](../../script/deploy/README.md)，外部依赖见[兼容性规格](https://github.com/LOVE20BSC/compatibility/blob/main/SPEC.md)。
- 首币历史份额来源见[首币公平发射说明](https://love20bsc.github.io/docs/core/fair-launch.html)。
