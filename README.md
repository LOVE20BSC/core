# LOVE20BSC Core

Core 为各代币社群提供共同的治理与铸币规则。成员通过流动性质押取得治理权，推举提案并投票。Core 按规则计算治理激励和提案激励。成员实际铸造的治理激励可累积为发射额度，达到门槛后换算为子币发射次数。

## 从你要做的事开始

| 目标 | 阅读入口 |
| --- | --- |
| 参与治理或发射子币 | [Core 参与规则](https://love20bsc.github.io/docs/core/) · [提案与投票](https://love20bsc.github.io/docs/core/proposal.html) · [术语表](https://love20bsc.github.io/docs/GLOSSARY.html) |
| 理解治理权和铸币机制的设计 | [Core 设计白皮书](https://love20bsc.github.io/core/whitepaper-core.html) |
| 从协议流程或合约名查找规则 | [协议模型](https://love20bsc.github.io/core/specs/00-protocol-model.html) · [开发规格索引](docs/specs/README.md) |
| 开发提案执行器 | [提案与推举](https://love20bsc.github.io/core/specs/05-submit.html) · [执行器回调接口](src/interfaces/IProposalExecutor.sol) · [如何开发一种新行动](https://love20bsc.github.io/action/developing-an-action.html) |
| 自定义首批代币的分配方式 | [子币发射](https://love20bsc.github.io/core/specs/08-launch.html) · [分发方回调接口](src/interfaces/distributor/ILaunchDistributor.sol) · [空投分发规格](https://love20bsc.github.io/core/specs/09-airdrop-distributor.html) |
| 核对合约实现 | [源码](src/) · [接口](src/interfaces/) · [测试](test/) · [治理流程集成测试](test/integration/MintRealIntegration.t.sol) |
| 部署和核对合约 | [部署手册](https://love20bsc.github.io/core/deploy/) · [网络配置](script/network/) · [本地开发网络创世空投快照](https://love20bsc.github.io/core/script/network/anvil31337_dev/airdrop.json) |

## 本地构建与测试

本仓使用 Foundry 1.8.1，[编译配置](foundry.toml)指定 Solidity 0.8.37。用 Git 克隆仓库后，在仓库根目录运行以下命令。

```sh
git submodule update --init --recursive
forge build --force --deny warnings
forge test --summary
```

本仓通过 Git 子模块引入 `libs`、OpenZeppelin Contracts 和 `forge-std`。依赖版本见 [foundry.lock](foundry.lock)，导入路径见 [remappings.txt](remappings.txt)。

[持续集成流程](.github/workflows/ci.yml)还包含静态检查、部署与网络校验脚本测试和事件校验。
