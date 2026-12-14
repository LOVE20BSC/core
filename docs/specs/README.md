# Core 规格

本目录按协议规则描述 Core 的外部行为，目标是让独立开发者可据此实现与协议一致的合约。规则不逐行翻译当前实现；ABI 以接口声明为准，网络参数以部署配置为准，测试用于验证规则而不代替规则。

## 按协议流程

| 阶段 | 规格 |
| --- | --- |
| 协议对象与共同约定 | [00 · 协议模型](00-protocol-model.md)、[01 · 共同规则](01-common-rules.md) |
| 创建成员身份 | [MemberNFT](02-member-nft.md) |
| 阶段与治理时间 | [Phase](03-phase.md) |
| 质押、治理权与退出 | [Stake](04-stake.md) |
| 创建和推举提案 | [Submit](05-submit.md) |
| 投票与快照 | [Vote](06-vote.md) |
| 激励预留与结算 | [Mint](07-mint.md) |
| 子币发射与次数 | [Launch / LOVE20Token](08-launch.md) |
| Merkle 份额领取 | [AirdropDistributor](09-airdrop-distributor.md) |

## 从合约查规则

| 自有生产合约 | 规格 |
| --- | --- |
| `MemberNFT` | [MemberNFT](02-member-nft.md) |
| `Phase` | [Phase](03-phase.md) |
| `Stake`、`StakeRoundHistory` | [Stake](04-stake.md) |
| `Submit` | [Submit](05-submit.md) |
| `Vote` | [Vote](06-vote.md) |
| `Mint` | [Mint](07-mint.md) |
| `Launch`、`LOVE20Token` | [Launch / LOVE20Token](08-launch.md) |
| `AirdropDistributor` | [AirdropDistributor](09-airdrop-distributor.md) |

接口声明位于 [`src/interfaces/`](../../src/interfaces/)。模块规格链接对应测试套件；测试通过记录关联代码提交或 CI 运行。第三方 DEX 兼容要求见 [Compatibility 规格](https://github.com/LOVE20BSC/compatibility/blob/main/SPEC.md)。跨仓部署与发布证据见 [Matt-Gov 组织验收](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/acceptance.md)。首币历史份额来源见[公共公平发射说明](https://github.com/LOVE20BSC/docs/blob/main/core/fair-launch.md)。
