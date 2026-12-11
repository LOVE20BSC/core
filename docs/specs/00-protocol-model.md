# 协议模型与部署参数

## 协议模型

每个 LOVE20 代币有一个 `parentTokenAddress`。首个代币的父币为 WETH，WETH 是协议树外根父币（由 Router.WETH() 读取）；普通发射的父币必须是已登记的 LOVE20 代币。发射次数记入被发射社区自己的代币维度。供应受 `MAX_SUPPLY` 限制，代币和治理状态在链上维护。

| 组件 | 职责 |
| --- | --- |
| MemberNFT | 成员身份 NFT |
| Stake | 流动性质押、加速质押、份额和手续费 |
| Submit / Vote | Proposal 创建、推举、投票和 Executor 回调 |
| Mint | 轮次激励预留、治理激励及 Proposal 激励结算 |
| Phase | 无业务语义的阶段 |
| LOVE20Token | 代币实例与代币树 |
| Launch | 首币部署、LOVE20Token 创建、发射次数、次数融合及子币发射 |
| AirdropDistributor | 首币和选用该分发方的子币的快照验证与分发 |

Core 不解释具体 Proposal 的业务字段。Proposal 直接绑定 Executor，应用通过 Executor 接入。

## 部署参数

以下为部署参数总览；各模块文件给出完整构造函数 ABI。部署配置中的示例值不等于固定值。所有合约都通过构造函数一次性注入依赖和参数，不再保留 `init`；地址绑定与部署安全见 [通用规则](01-common-rules.md#部署与安全)，首币流程见 [Launch](08-launch.md#部署与首个代币)。

可直接用于实现的 ABI 唯一来源是 core 仓库的 [`src/interfaces/`](../../src/interfaces)。

| 所属组件 | 参数 | 含义与单位 |
| --- | --- | --- |
| MemberNFT 构造参数 | `baseDivisor` | 首币未铸造量的费用除数；状态变量和公开 getter 为 `BASE_DIVISOR`，如 `1e8` |
| MemberNFT 构造参数 | `bytesThreshold` | 短名称字节阈值；状态变量和公开 getter 为 `BYTES_THRESHOLD`，如 `7` |
| MemberNFT 构造参数 | `multiplier` | 每缩短一字节的费用倍数；状态变量和公开 getter 为 `MULTIPLIER`，如 `10` |
| MemberNFT 构造参数 | `maxNameLength` | 最大字节数；状态变量和公开 getter 为 `MAX_NAME_LENGTH`，如 `32` |
| Phase 构造参数 | `ORIGIN_BLOCKS`、`ORIGIN_PHASE_BLOCKS`、`TARGET_SECONDS`、`ADJUST_THRESHOLD`、`SYNC_OBSERVATION_LIMIT` | 启动区块、初始区块数、每个 Phase 的目标自然时长（秒，7 天为 `604800`）、偏差阈值、单次同步回溯上限；五项均须大于零，偏差阈值使用 `1e18` 精度且不超过 `1e18` |
| AirdropDistributor | `launchAddress`、`phaseAddress`、`genesisTokenAddress` | Launch、时间与首币地址；前向引用由部署脚本预测并核对 |
| AirdropDistributor | `genesisMerkleRoot`、`genesisClaimDelayRounds`、`genesisSnapshotUri` | 首币份额根、延迟 Phase 数与本网络快照 URI；构造期写入，URI 非空且最多 256 字节，此后不可更新 |
| Stake | `PHASE_ADDRESS`、`MEMBER_NFT_ADDRESS`、`VOTE_ADDRESS`、`LAUNCH_ADDRESS`、`ROUTER_ADDRESS`、`PAIR_FACTORY_ADDRESS` | 时间、身份、当前轮投票/推举检查、Launch 代币登记、路由和 Pair Factory 依赖；Stake 通过 Vote 已绑定的 Submit 读取推举记录；在 Stake 侧 Pair Factory 只用于读取 Launch 已创建或复用的 Pair |
| Stake | `promisedWaitingPhasesMin`、`promisedWaitingPhasesMax` | 承诺解锁期的最小、最大 Phase 数 |
| Stake | `feeSettlementRatio` | 单笔手续费结算占 Pair 的 LP 有效供应的比例，`1e18` 表示 100%（如 `25e14` 为 0.25%）。乘以有效供应并向下取整后得到单笔处理量与触发阈值。标准部署要求比例不超过 0.25%，见 [Stake](04-stake.md#手续费结算与销毁) |
| Stake | `swapFeeForLpRatio`、`swapFeeForProtocolRatio` | `DexConfig` 中归 LP 和归 DEX 协议的费率，均用 `1e18` 表示 100%。两项须与实际 DEX 一致，见 [Stake](04-stake.md) |
| Submit | `PHASE_ADDRESS`、`STAKE_ADDRESS`、`MEMBER_NFT_ADDRESS` | 时间、质押和身份依赖 |
| Submit | `submitMinRatio` | 推举门槛，`1e18` 表示 100%，如 `1e16 = 1%` |
| Vote | `PHASE_ADDRESS`、`STAKE_ADDRESS`、`SUBMIT_ADDRESS`、`MEMBER_NFT_ADDRESS`、`MINT_ADDRESS` | 时间、治理权、提案、身份和激励预留依赖。部署脚本在构造 Vote 时传入预测的 Mint 地址 |
| Mint | `PHASE_ADDRESS`、`VOTE_ADDRESS`、`SUBMIT_ADDRESS`、`LAUNCH_ADDRESS`、`MEMBER_NFT_ADDRESS` | 时间、投票、提案、发射和身份依赖。Mint 从 Vote 读取加速份额快照，直接从 Phase 判断轮次是否结束 |
| Mint | `proposalRewardMinVoteRatio` | 提案激励门槛；状态变量和公开 getter 为 `PROPOSAL_REWARD_MIN_VOTE_RATIO`，`1e18` 表示 100%，如 `5e16 = 5%` |
| Mint | `roundRewardGovRatio`、`roundRewardProposalRatio` | 治理池、提案池占可用供应的比例；状态变量和公开 getter 为 `ROUND_REWARD_GOV_RATIO`、`ROUND_REWARD_PROPOSAL_RATIO`，`1e18` 表示 100%，如 `1e17 = 10%` |
| Stake | `boostStakeSupplyFactor` | 单人加速质押上限基数 `C` 的已铸造比例因子 `F`；状态变量和公开 getter 为 `BOOST_STAKE_SUPPLY_FACTOR`，默认 `2`，建议 `1..10`（仅建议，不作校验条件） |
| Stake | `boostStakeMultiplier` | 单人加速质押上限的倍数 `M`；状态变量和公开 getter 为 `BOOST_STAKE_MULTIPLIER`，默认 `5`，建议 `1..20`（仅建议，不作校验条件），不随轮次变化 |
| Launch | `MINT_ADDRESS`、`MEMBER_NFT_ADDRESS`、`PAIR_FACTORY_ADDRESS` | 铸造、身份与建池依赖；每个代币在创建时即创建或复用 Pair |
| Launch | `ROOT_PARENT_TOKEN_ADDRESS` | 根父币（Router.WETH() 读取）；首币的父币与建池报价资产，不再承担计数维度，也不是可发射父币 |
| Launch | `distributor`、`name`、`symbol` | 首币分发目标、名称和符号；首币固定使用 `NoCallback`，`distributor` 非零 |
| Launch | `launchCountThresholdRatio` | 发射次数阈值比例；状态变量和公开 getter 为 `LAUNCH_COUNT_THRESHOLD_RATIO`，`1e18` 精度，如 `1e17 = 10%` |
| Launch | `maxLaunchCount` | 每社区累计次数上限；状态变量和公开 getter 为 `MAX_LAUNCH_COUNT`，如 `100` |
| Launch | `tokenSymbolLength` | 子币符号固定 UTF-8 字节长度，汉字占 3 字节；状态变量和公开 getter 为 `TOKEN_SYMBOL_LENGTH`，长度与字符集校验见 [Launch](08-launch.md#普通发射) |
| Launch | `launchAmount`、`maxSupply` | 首批/最大铸币上限，构造函数固定；状态变量和公开 getter 为 `LAUNCH_AMOUNT`、`MAX_SUPPLY`；`0 < launchAmount <= maxSupply` |

上表的 Launch 行按含义分组，不表示传参顺序；`Launch` 构造函数只接受一个 `LaunchInitParams`，实参顺序即结构体字段顺序（依赖地址 → 分发目标 → 经济与符号参数 → 供应量 → 首币元数据），参数表中的名字与字段名一致。结构体定义见 [`ILaunch.sol`](../../src/interfaces/ILaunch.sol)。

`MemberNFT` 的首币地址在其构造函数中传入，部署脚本从已部署的 `Launch.FIRST_TOKEN_ADDRESS()` 读取真实地址；公开 getter 保持旧名 `LOVE20_TOKEN_ADDRESS()`。MemberNFT 不保存 Launch 地址。Launch 在构造函数内创建首币并把地址记录为 `FIRST_TOKEN_ADDRESS`（派生状态、非入参，经同名 getter 公开）；首币身份只由该地址判定。Launch 的首币分发地址、名称、符号和供应量配置统一见 [Launch](08-launch.md)。Pair Factory 由 Launch 与 Stake 共用：Launch 在创建代币时创建或复用 Pair，Stake 只在首次质押时读取该 Pair；Router 只属 Stake，用于父币手续费换币。

## 实现约束

- 全部 Core 合约都通过构造函数创建；部署顺序固定为 `Phase → AirdropDistributor → Launch → MemberNFT → Stake → Submit → Vote → Mint`。依赖后部署合约的地址由脚本按部署者 nonce 预测（`AirdropDistributor`、`MemberNFT`、`Vote`、`Mint` 四处前向引用），并在对应合约部署后立即核对。
- 构造函数不设调用者限制、不保存部署者地址，不访问尚未部署的预测地址。对已部署依赖的必要调用由各模块规格登记。部署脚本校验静态参数和实际绑定，详见[通用规则](01-common-rules.md#部署与安全)。
- Vote 首票触发两池预留。Mint 用轮末冻结的实投总票数计算提案门槛与份额。轮末有票但未达标的提案通过 `burnProposalReward` 逐项释放预留额度。
- 参数有效范围和组合限制以各模块规格为准；表中示例值不是默认部署配置。
- **以 Round 为键的历史查询按载荷分两种口径**，分界是「取该轮的时点值」还是「取该轮的记录集合」，不按模块划分：
  - 取时点值（单值历史，如 Stake 的 `govPower`、`validBoostShares` 及其社区口径 `totalGovPower`、`totalValidBoostShares`）：传入尚未开始的未来 Round 回滚 `RoundNotStarted(requestedRound, currentRound)`，不得把最近一条记录当作未来轮的值返回。
  - 取该轮记录集合（如 Submit 的 `submitInfos`）：未来 Round 与无记录的已开始 Round 一致，返回空集合与 `0`，不回滚。
  - 两种口径都只针对历史查询；写入口校验未来轮不属于本节，按各模块条件表执行。
  - Submit 的推举门槛、Vote 的治理票上限与加速快照、链群激活门槛及验证者申请资格均取当前 Phase 的质押账本。Group Chat 社区群的治理封禁权重和四个 Manager 的社区总治理权也取当前 Phase，行动群的个人封禁权重取当前治理轮投给该行动的实票。
  - 激励上限的取值时点由 Executor 决定。LP 行动在成员结算时读取当前 Phase 的治理权，结算后保留该比率。链群服务读取来源社区在该行动轮验证阶段（`round + 2`）的治理权时点值。详见 [LP 结算](https://github.com/LOVE20BSC/action/blob/main/docs/specs/04-lp-executor.md)与[链群服务结算](https://github.com/LOVE20BSC/action/blob/main/docs/specs/06-service-executor.md)。
