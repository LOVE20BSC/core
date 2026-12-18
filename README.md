# LOVE20BSC Core

Core 为各代币社群提供共同的治理与铸币规则。成员通过流动性质押取得治理权，推举提案并投票。Core 按规则计算治理激励和提案激励。成员实际铸造的治理激励可累积为发射额度，达到门槛后换算为子币发射次数。

## 从你要做的事开始

| 目标 | 阅读入口 |
| --- | --- |
| 参与治理或发射子币 | [Core 参与规则](https://github.com/LOVE20BSC/docs/blob/main/core/index.md) · [提案与投票](https://github.com/LOVE20BSC/docs/blob/main/core/proposal.md) · [术语表](https://github.com/LOVE20BSC/docs/blob/main/GLOSSARY.md) |
| 理解治理权和铸币机制的设计 | [Core 设计白皮书](docs/whitepaper-core.md) |
| 从协议流程或合约名查找规则 | [协议模型](docs/specs/00-protocol-model.md) · [开发规格索引](docs/specs/README.md) |
| 开发提案执行器 | [提案与推举](docs/specs/05-submit.md) · [执行器回调接口](src/interfaces/IProposalExecutor.sol) · [如何开发一种新行动](https://github.com/LOVE20BSC/action/blob/main/docs/developing-an-action.md) |
| 自定义首批代币的分配方式 | [子币发射](docs/specs/08-launch.md) · [分发方回调接口](src/interfaces/distributor/ILaunchDistributor.sol) · [空投分发规格](docs/specs/09-airdrop-distributor.md) |
| 核对合约实现 | [源码](src/) · [接口](src/interfaces/) · [测试](test/) · [治理流程集成测试](test/integration/MintRealIntegration.t.sol) |
| 部署和核对合约 | [部署手册](script/deploy/README.md) · [网络配置](script/network/) |

## 本地构建与测试

本仓使用 Foundry 1.8.1，[编译配置](foundry.toml)指定 Solidity 0.8.37。用 Git 克隆仓库后，在仓库根目录运行以下命令。

```sh
git submodule update --init --recursive
forge build --force --deny warnings
forge test --summary
```

本仓通过 Git 子模块引入 `libs`、OpenZeppelin Contracts 和 `forge-std`。依赖版本见 [foundry.lock](foundry.lock)，导入路径见 [remappings.txt](remappings.txt)。

[持续集成流程](.github/workflows/ci.yml)还包含静态检查、部署与网络校验脚本测试和事件校验。
