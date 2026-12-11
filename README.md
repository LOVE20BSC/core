# LOVE20BSC Core

Core 负责 MemberNFT、Phase、Stake、Proposal、Vote、Mint、LOVE20Token 和 Launch。

## 文档入口

| 目标 | 权威入口 |
| --- | --- |
| 面向社区的协议规则与术语 | [LOVE20 协议文档](https://github.com/LOVE20BSC/docs/blob/main/index.md) · [正式术语表](https://github.com/LOVE20BSC/docs/blob/main/GLOSSARY.md) |
| Core 合约的预期行为与验收 | [Core 开发规格](docs/specs/README.md) · [跨仓验收标准](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/acceptance.md) |
| 合约工程、ABI、事件、错误与依赖规范 | [合约开发规范](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/dev-standards.md) · [事件规范](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/event-standards.md) · [错误规范](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/error-standards.md) |
| 本仓实现、接口、测试与部署 | `src/`、`test/`、[`script/deploy/README.md`](script/deploy/README.md)；实际行为以源码、测试和目标提交为准 |
| Core 设计背景 | [Core 设计白皮书](docs/whitepaper-core.md)，用于理解设计论证；具体实现规则以规格、源码与测试为准 |


## 依赖

| 子模块 | 用途 |
| --- | --- |
| `lib/libs` | 跨仓共享 Solidity 原语；本仓是 `action`、`group-chat` 的版本权威 |
| `lib/openzeppelin-contracts` | 标准 ERC 与数学库；同上 |
| `lib/forge-std` | 测试与脚本 |

下游经嵌套依赖使用本仓的 `libs` 与 OpenZeppelin；版本由子模块 gitlink 与 `foundry.lock` 在同一提交固定，`.gitmodules` 声明路径与 URL。生产源码通过 `@libs/`、`@openzeppelin/contracts/` 别名导入直接依赖，`remappings.txt` 是实际解析表。规则见 [合约开发规范](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/dev-standards.md) §3.2。

## 当前状态

- `src/LOVE20Token.sol`：已完成 BSC 版，构造函数接收名称、符号、首批供应量、最大铸币上限、`distributor`、`minter` 和父币。
- `src/Launch.sol`：已完成 BSC 版，负责首币部署、代币创建与登记、发射次数账本、次数融合和子币发射。
- `src/MemberNFT.sol`：已完成 BSC 版成员身份 NFT，首币地址在构造函数传入（部署脚本从 `Launch.FIRST_TOKEN_ADDRESS()` 读取）。
- `src/Phase.sol`：已完成 BSC 版无业务语义的阶段，含同步观测分页查询与动态校准。
- `src/Stake.sol`：已完成 BSC 版流动性质押、加速质押、份额与手续费重分类、按轮次的治理权与加速份额账本。
- `src/Submit.sol`：已完成 BSC 版 Proposal 创建与推举，含创建与推举两个 Executor 回调。
- `src/Vote.sol`：已完成 BSC 版本轮投票、票数上限与加速快照，含 Executor 投票回调。
- `src/Mint.sol`：绑定的 Vote 在首笔正数投票时触发两池预留。Mint 负责治理激励、提案激励结算及发射额度生成。
- `src/distributor/AirdropDistributor.sol`：已完成 BSC 版 Merkle 快照分发，按份额比例动态分配并支持按轮次延迟空投铸造；同一实例服务首币与普通发射的子币，各子币配置与空投铸造账本互相隔离。份额分母固定为 `1e18`，链下快照必须归一化到精确 `1e18`。首币快照 URI 在构造时固定；每个网络的公开配置与快照通过 GitHub Pages 发布，见 `script/deploy/README.md`。
- `src/interfaces/`：与冻结自有声明保持一致，标准能力通过 OpenZeppelin 继承补齐；分发扩展点接口放在 `src/interfaces/distributor/`。
- `test/compat/`：真实 V2 子集 `RealV2.sol` 与前序审计修复的回归证据 `CoreSecurityPoC.t.sol`，随 `forge test` 在 CI 执行。

每个提交只做一个行为变化，并附带编译、测试和 ABI 差异说明。
