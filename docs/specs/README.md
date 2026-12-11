# Core 规格

Core 定义治理、统一身份、时间线和基础子币发射。按编号阅读；标为“待确认”的规则尚不能作为实现定案。

| 文档 | 职责 |
| --- | --- |
| [00-protocol-model.md](00-protocol-model.md) | 协议模型、组件与部署参数 |
| [01-common-rules.md](01-common-rules.md) | 主体、编号、精度和安全约束 |
| [02-member-nft.md](02-member-nft.md) | 身份、名称、铸造费用 |
| [03-phase.md](03-phase.md) | 阶段、同步观测和动态校准 |
| [04-stake.md](04-stake.md) | 质押、手续费、解锁与融合 |
| [05-submit.md](05-submit.md) | Proposal 创建、推举与 Submit 回调 |
| [06-vote.md](06-vote.md) | Proposal 投票、快照与 Vote 回调 |
| [07-mint.md](07-mint.md) | 激励准备、铸造、销毁 |
| [08-launch.md](08-launch.md) | Launch 构造函数首币部署、LOVE20Token 创建、发射次数账本、代币登记与查询 |
| [09-testing.md](09-testing.md) | 验收 |
| [10-airdrop-distributor.md](10-airdrop-distributor.md) | 首币与普通发射的 Merkle 快照分发、空投铸造与轮次延迟 |

建议阅读顺序：协议模型、身份与时间、质押、推举与投票、激励、发射和验收。该阅读顺序不等于部署顺序，部署顺序固定为 `Phase → AirdropDistributor → Launch → MemberNFT → Stake → Submit → Vote → Mint`，见 Launch。

[跨仓领域上下文](https://github.com/LOVE20BSC/matt-gov/blob/main/CONTEXT.md) · [历史迁移差异](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/specs/CHANGES-core.md) · [ABI 接口](../../src/interfaces)
