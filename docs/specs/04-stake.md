# Stake

Stake 按 `tokenAddress + memberId` 维护流动性质押和加速质押，不发行 SL/ST 凭证。两类资产共享解锁生命周期。**减项收紧、增项开放**：解锁、提取、融合源侧要求调用者是持有人；`stakeLiquidity`、`stakeBoost` 与融合目标侧只要求 `memberId` 存在，任何人可代为增加（见[通用规则](01-common-rules.md#无许可增项)）。

## 状态

结构体和完整 ABI 见 [`IStake.sol`](../../src/interfaces/IStake.sol)。

| 字段 | 含义 |
| --- | --- |
| `liquidityShares` / `boostShares` | 成员流动性质押份额 / 加速质押份额 |
| `promisedWaitingPhases` | 承诺解锁期，单位 Phase |
| `unlockRequestPhase` | 申请 Phase；0 表示未申请 |
| `lastMajorStakeRound[tokenAddress][memberId]` | 最近一次存入或接收融合时，新增流动性份额或加速份额严格超过该成员原有同类份额的轮次。融合等待期以此起算。提取或作为来源融合后清零 |
| `firstGovPowerRound`（成员级） | 当前仓位的**首次获取治理权的 Round**：`liquidityShares` 由 0 变为非 0 的那一轮写入，追加质押与提高等待期都不改写；`withdraw` 清空整个成员记录时一并归零，再次质押从新的那一轮重新记。0 表示当前没有仓位。加速质押不写该字段（它本身不产生治理权） |
| `firstGovPowerRound`（社区级） | 该社区**首次获取治理权的 Round**：社区第一笔流动性质押所在轮写入，**此后永不变更、永不重置**——全体成员提取完毕后仍保留原值。`mergeStake` 不改写它 |
| `totalLiquidityShares` / `totalBoostShares` | 社区份额总量 |
| `lastWithdrawableLp` | 上次结算后的可提取 LP 基准 |
| `lastFeeLp` | 上次结算后的协议增值 LP 基准 |
| `lastSqrtKOfLp` | 上次结算的 sqrt(k) 基准 |
| `lastSettlePhase[tokenAddress]` | 上次**实际**结算的 Phase；等于当前 Phase 时本 Phase 不再结算，仅内部使用、不对外提供 getter |
| `govPower[tokenAddress][round][memberId]` | 成员在指定治理 Round 的**有效治理权**（该轮治理票数上限）：`stakeLiquidity`、`increasePromisedWaitingPhases` 和提升等待期的 `stakeBoost` 可增加，申请解锁清零，融合按源→目标搬移；未开始的 Round 回滚 `RoundNotStarted` |
| `validBoostShares[tokenAddress][round][memberId]` | 成员在指定治理 Round 的**有效**加速份额：`stakeBoost` 加、申请解锁清零、融合按源→目标搬移；未开始的 Round 回滚 `RoundNotStarted` |
| `totalGovPowerAdded[tokenAddress][round]` / `Removed` | 截至该 Round 的**累计**有效治理权增量 / 减量。两者的差就是社区总治理权 |
| `totalValidBoostSharesAdded[tokenAddress][round]` / `Removed` | 截至该 Round 的**累计**有效加速份额增量 / 减量。两者的差就是社区有效加速份额总量 |
| `pairAddress[tokenAddress]` | 社区对应的 Uniswap V2 兼容 Pair 地址 |
| `totalBurnedToken[tokenAddress]` | 社区代币全局累计销毁量 |
| `totalParentTokenBurned[tokenAddress]` | 该社区手续费中父币的累计数量（换币前） |
| `totalLiquidityTokenAmount[tokenAddress]` | 流动性质押中的**社区代币本金**台账：入池时按实际转入量增加，提取时按份额占比减少。只读该台账、不读 Pair 现货储备，因此不受捐赠与闪电贷影响；内部映射，对外由 `liquidityTokenAmount(tokenAddress)` 暴露 |
| `BOOST_STAKE_SUPPLY_FACTOR` | 单人加速质押上限基数 `C` 的部署因子 `F`（`uint256 public`，默认 2，建议 1–10，仅建议不作校验） |
| `BOOST_STAKE_MULTIPLIER` | 单人加速质押上限的部署倍数 `M`（`uint256 public`，默认 5，建议 1–20，仅建议不作校验） |
| `LIQUIDITY_TOKEN_EQUIVALENCE_FACTOR` | 恒定 `2`：Uniswap V2 双边等值折算因子（`uint256 public constant`） |

`totalLp` 不是存储字段：`totalStake()` 与 `_updateSqrtKBaseline` 都在使用时由 `lastWithdrawableLp + lastFeeLp` 派生，值等于合约记账的 LP 总量（不含他人主动转入的 LP）。

## 流动性质押与手续费

构造函数固定 `PHASE_ADDRESS`、`MEMBER_NFT_ADDRESS`、`VOTE_ADDRESS`、`LAUNCH_ADDRESS`、`DexConfig`、`PROMISED_WAITING_PHASES_MIN`、`PROMISED_WAITING_PHASES_MAX`、`FEE_SETTLEMENT_RATIO`、`BOOST_STAKE_SUPPLY_FACTOR` 和 `BOOST_STAKE_MULTIPLIER`。任何人可以部署，并按下述规则校验 DEX 费率、保存配置及约分后的系数。部署脚本按 nonce 预测 `VOTE_ADDRESS`，并在 `Vote` 部署后核对 `Stake.VOTE_ADDRESS()`。

每个社区的唯一 Pair 由 [Launch](08-launch.md) 在发射该代币的同一笔交易内创建或复用；`Stake` 在首次质押时通过 `PAIR_FACTORY_ADDRESS.getPair(tokenAddress, parentTokenAddress)` 读取并保存，为零地址时回滚 `PairMissing(tokenAddress)`。**`Stake` 的所有入口都只接受 Launch 已登记的代币，只读取已登记的 Pair，不创建 Pair**，未登记回滚 `TokenNotRegistered(tokenAddress)`，无 Pair 回滚 `PairMissing(tokenAddress)`。

调用者提供社区代币与父币的期望数量。`stakeLiquidity` 不承担滑点容忍度校验，只按 Pair 储备把收到的两种币**尽可能**放进流动性质押——按储备比例一侧取期望值、另一侧按比例折算，只转入折算后的数量，再直接向 Pair 铸出 LP；**折算后放不下的部分不转账、留在调用者手里**（它们从未进入 Stake，无需退款）：

```text
parentTokenAmountOptimal = floor(tokenAmountDesired * reserveParent / reserveToken)
tokenAmountOptimal      = floor(parentTokenAmountDesired * reserveToken / reserveParent)
```

先算父币方向；该值不超过期望值时入池 `(期望代币量, 折算父币量)`，否则改算代币方向并入池 `(折算代币量, 期望父币量)`。折算保留一侧全额、削减另一侧，因此只可能一侧有剩余，或比例一致时两侧都无剩余。折算只是**纯比例计算**，不含任何容差、上限或回滚：比例失衡不 revert，只是静默少押、剩余留在自己钱包——资产无损，但少了偏离提醒。外围集成可按实际到账份额设置最小量。`LOVE20Hub` 在调用 `Stake.stakeLiquidity` 后以返回的 `liquiditySharesAdded` 校验 `minLiquidityShares`，不足时整笔交易回滚。Pair 任一侧储备为零时不做折算，直接采用期望数量。Pair 铸出的 LP 数量为零时回滚 `ZeroLiquidityMinted()`；该分支保留给“返回 0 而不是回滚”的 V2 兼容 Pair，参考实现会先以 `INSUFFICIENT_LIQUIDITY_MINTED` 回滚。添加 LP 成功后按 LP 数量计份额，并按实际转入的社区代币数量增加本金台账 `totalLiquidityTokenAmount[tokenAddress]`；提取时移除 LP 并返还双币，同时按 `floor(liquidityShares × T / totalLiquidityShares)` 扣减该台账。

`stakeLiquidity` 与 `stakeBoost` **不要求调用者持有该 `memberId` 的 NFT**，只调用 `ownerOf(memberId)` 校验存在（见[通用规则 · 无许可增项](01-common-rules.md#无许可增项)）。任一地址都可以为任意已存在的 `memberId` 增加质押，通过 `safeTransferFrom` 从 `msg.sender` 转入资产。**已写入的等待期不可被第三方改写**：调用者不是该 NFT 持有人时，只要该成员记录的 `promisedWaitingPhases` 已非零，传入值就必须等于现有值，否则按下面的顺序回滚；未写过（`== 0`）的记录允许调用者自由指定（含 `MAX`）。判据是等待期本身，与 `mergeStake` 判空的 `targetHadPosition`（按份额）是两个不同的判据，各自服务于自己的规则。

份额铸造公式（必须在手续费重分类之后计算）：

```text
sharesMinted = totalLiquidityShares == 0 or lastWithdrawableLp == 0
    ? lpMinted
    : floor(totalLiquidityShares * lpMinted / lastWithdrawableLp)
```

已有份额但重分类后的 `lastWithdrawableLp == 0` 时，新存入的份额等于本次 `lpMinted`。原有份额仍占合计份额的 `S0 / (S0 + lpMinted)`（`S0` 为原份额总量）。

手续费重分类公式（必须在份额铸造之前执行）：

```text
effectiveSupply  = pairTotalSupply + pendingProtocolFeeLp
currentSqrtKOfLp = floor(sqrt(reserve0 * reserve1) * totalLp / effectiveSupply)
newWithdrawableLp = floor(lastWithdrawableLp * lastSqrtKOfLp / currentSqrtKOfLp)
newFeeLp = totalLp - newWithdrawableLp
```

`totalLp` 是合约记账的 LP 总量（`lastWithdrawableLp + lastFeeLp`），`pairTotalSupply` 是 Pair 的 LP 总供应。两者必须同一口径：基线 `lastSqrtKOfLp` 与重分类都用记账量计算，任何人主动转入的 LP 既不影响基准也不进入可提取量，避免重分类两侧基数不一致。仅当 `currentSqrtKOfLp > lastSqrtKOfLp` 时重分类手续费；`effectiveSupply == 0`、`currentSqrtKOfLp == 0` 或基准未增长时跳过结算，不能先除零再判断。结算更新 `lastWithdrawableLp`、`lastFeeLp` 和 `lastSqrtKOfLp`；`totalLp` 不落存储，`totalStake()` 与 `_updateSqrtKBaseline` 都在使用时由 `lastWithdrawableLp + lastFeeLp` 派生。

**协议费（`pendingProtocolFeeLp`）与分母口径。** 开启协议费时，Pair 的 `mint` / `burn` 会先调用 `_mintFee`，再使用增加后的 LP 总供应。原版 Uniswap V2 的协议费系数为 `5`，对应将 √K 增长的 `1/6` 铸为协议费 LP。这个配置的公式如下。其他兼容 DEX 使用各自费率，见下文 `DexConfig`。

```text
pendingProtocolFeeLp = floor(pairTotalSupply * (rootK - rootKLast) / (rootK * 5 + rootKLast))
effectiveSupply      = pairTotalSupply + pendingProtocolFeeLp
```

`rootK = sqrt(reserve0*reserve1)`，`rootKLast = sqrt(kLast)`。配置的协议费率为零、`feeTo == address(0)`、`kLast == 0` 或 `rootK <= rootKLast` 时，`pendingProtocolFeeLp` 为零，`effectiveSupply` 等于 `pairTotalSupply`。重分类、基准更新、双币折算、可销毁检查与结算单位使用 `effectiveSupply`，以计入 Pair 会先铸出的协议费 LP。

Stake 通过 `staticcall` 读取 `kLast()` 与 `feeTo()`。探测失败或返回数据短于 32 字节时按零处理。接入新 DEX 时须核对 Pair 的实际协议费和派发公式。 [Compatibility 验证规格](https://github.com/LOVE20BSC/compatibility/blob/main/SPEC.md)

**DEX 配置 `DexConfig`（构造参数）。** 描述 Stake 接入的 DEX，四个字段作为一条记录一起传入：

```solidity
struct DexConfig {
    address router;                  // 与 pairFactory 必须属于同一次部署
    address pairFactory;
    uint256 swapFeeForLpRatio;       // 1e18 定点，手续费中归 LP 的部分
    uint256 swapFeeForProtocolRatio; // 1e18 定点，归 DEX 协议的部分；0 = 无协议费
}
```

Router、Factory 和两项费率描述同一个 DEX，因此一起传入。`DeployCore` 在广播前检查 Router 和 Factory 已部署，并确认 `Router.factory()` 指向该 Factory。Stake 构造函数在保存原始费率和计算约分系数前，要求 `lp > 0`、`protocol < lp`、`lp + protocol < 1e18`。`lp` 为零时无法保证有效的约分系数。`protocol >= lp` 对应 DEX 协议取得至少一半的 √K 增长，超出支持范围。两项费率之和等于 `1e18` 时，手续费会覆盖全部交易输入量。`protocol == 0` 表示无协议费，约分结果为 `(0, 1)`，待铸协议费 LP 按零计算。

两个费率之和是 pair 实际收取的手续费率，其比值决定 `_mintFee` 的 √K 增长分成。Stake 把这两个值**原样**存储（不约分），以便部署校验逐字比对，也让下游（periphery Hub）直接读取而不必重复声明；同时内部存约分后的 `(a, b) = (protocol, lp) / gcd` 供计算：

```text
T = S * g * a / (b * rootK + a * rootKLast)      g = rootK - rootKLast
```

这与 periphery Hub 的 `_totalSupplyAfterFeeMint` 是同一个式子，因此两个合约算出的数逐位一致。与 Uniswap V2 的经典形式 `T = S*g/(rootK*c + rootKLast)` 对照，两边同除 `a` 即得 `c = b/a = lp/protocol`，所以两种写法等价——**但只有分数形式能精确表达非整数比**。PancakeSwap 主网是 0.17%/0.08%，约分后 `17/8`；整数 `c` 无法表示，用 2 或 3 近似会分别偏差 +4.2% / −21.9%（对照链上实测 `2919716218400518`，分数形式精确命中）。

`c` 与交易手续费率正交：费率决定 √K 增长得多快，`c = lp/protocol` 决定这份增长怎么分。因此两个数完备。

| DEX | lp / protocol | `c` | 协议抽成 |
| --- | --- | --- | --- |
| Uniswap V2（含 `dex/` 自部署，`feeTo` 永久为零） | 0.30% / 0 | 无定义 | 0（预测短路） |
| 同一 DEX 若开启协议费 | 0.25% / 0.05% | 5 | 1/6 ≈ 16.67% |
| PancakeSwap 主网 | 0.17% / 0.08% | 17/8 | 32% |
| PancakeSwap 测试网 | 0.15% / 0.05% | 3 | 25% |

**本地部署必须写 `protocol = 0`。** `dex/` 自部署的工厂以 `feeToSetter = address(0)` 部署，`feeTo` 永久为零（`dex/docs/adr/0001`），因此该 DEX 从不铸造协议费 LP。若把这里配成非零，Stake 会预测一笔永不发生的 treasury mint，periphery Hub 也会把该 DEX 当作「有协议费」，两边同时算错。`protocol == 0` 时约分为 `(0, 1)`，预测在 `_feeNumerator == 0` 处短路，所有分母退化为 `pairTotalSupply`，行为与引入本机制前逐位一致。

配置与链上不符会**静默**偏离而非回滚（把 `c=3` 的 DEX 配成 5，实测 10% 增长下本金收回率从 100.00% 掉到 99.23%），因此部署脚本校验这两个值、`21_check.sh` 断言链上读数与配置一致。

**确定性。** `_mintFee` 是 `(totalSupply, kLast, reserve0, reserve1)` 的纯整数函数，四个输入在同一笔交易内都可读，因此「下一次 mint/burn 会铸出多少协议费 LP」在触发之前就是确定的，预测值与 Pair 实际铸出量逐位相等（含 Stake 自己 `pair.mint` 消费掉该预测值的那一步）。

**流动性质押的执行顺序**：先重分类手续费（更新 `lastWithdrawableLp`），再按新的 `lastWithdrawableLp` 计算份额。两个公式都以 `lastWithdrawableLp` 为输入，顺序错误会导致份额和手续费计算错误。

存入和手续费结算共用同一个重分类步骤。查询按同一套规则预览可提取 LP 和手续费 LP。每份用于 LP 记账的 Pair 快照都包含该时点的 `effectiveSupply`。存入、提取或实际结算手续费后，用最新的 Pair 状态和记账 LP 更新基准。

提取用手续费结算结束时的 Pair 快照判断可提取 LP 能否销毁。仅重分类时沿用重分类快照，实际结算后重新读取 Pair。销毁可提取 LP 或直接转给成员后也重新读取 Pair。LP 折算为零时，沿用结算结束时的快照更新基准。

手续费是质押 LP 的 √K 增值中归属 LP 的部分。Stake 用上述有效供应处理 DEX 自身的协议费。交易费和外部转入导致的储备增长都参与计算。`sync` / `mint` / `burn` 更新的储备进入后续基准，尚未进入储备的余额由 Pair 的 `skim` 处理。重分类后可提取 LP 下降，相同的新存入 LP 对应更多份额。

例（整数模型）：原可提取 LP 为 120，旧/新 sqrt(k) 基准为 100/120，重分类后可提取 LP 为 100、手续费 LP 为 20。原总份额为 120 时，新存入 100 LP 得到 120 份额。

## 手续费结算与销毁

任何人都可调用 `settleFees(tokenAddress)` 结算手续费。提取本金前也会自动结算。每次先重分类以更新用于后续定价的 `withdrawableLp`。

**一、每个社区每个 Phase 最多结算一次。** 单笔上限只约束一次调用，同一笔交易内重复调用即可把额度刷完，所以必须有这条按 Phase 的限频才能让上限真正成立。

**二、单笔结算量就是一个阈值单位。**

```text
settlementUnit = floor(effectiveSupply * FEE_SETTLEMENT_RATIO / 1e18)
```

`FEE_SETTLEMENT_RATIO` 按 Pair 的有效 LP 供应量设定单笔结算比例。`1e18` 表示 100%，`25e14` 表示 0.25%。部署时要求 `0 < FEE_SETTLEMENT_RATIO <= MAX_FEE_SETTLEMENT_RATIO`，上限为 `2.5e15`。

单笔实际处理量为一个 `settlementUnit`。实际结算须同时满足四项条件。结算单位为正，重分类后的 `feeLp >= settlementUnit`，该社区在本 Phase 尚未成功结算，并且销毁一个单位 LP 预计在 Pair 两侧都能得到非零产出。条件未齐时保留重分类结果和待结算手续费。可提取 LP 归零时按同一组条件结算。

手续费 LP 的上限是社区记账 LP `L = lastFeeLp + lastWithdrawableLp`。`L < settlementUnit` 时只能重分类。社区记账 LP 占比低于配置值时，`L` 仍可能等于向下取整后的 `settlementUnit`。在这个边界上，全部记账 LP 重分类为手续费且其他条件满足时可以结算。

在连续近似下，设 `s = L / effectiveSupply`、`r = FEE_SETTLEMENT_RATIO / 1e18`。若 `s > r`，首次达到阈值所需的 √K 增长满足 `g / (1 + g) >= r / s`，即 `g >= (r / s) / (1 - r / s)`。例如 `r = 0.25%`、`s = 1%` 时约需 33% 的 √K 增长。`s = r` 时，连续模型只有在全部可提取 LP 转为手续费的极限下才达到阈值。合约实际使用上面的整数边界。

结算按 `processedFeeLp / effectiveSupply` 的比例取出流动性，再将其中的父币兑换为社区代币。`processedFeeLp` 向下取整，实际结算比例至多为配置值。结算上限和按 Phase 限频控制单次成交规模及结算频率。部署脚本检查 `0 < FEE_SETTLEMENT_RATIO <= 2.5e15`，实际价格影响取决于 Pair 储备和 DEX 费率。

销毁前用 Pair 快照检查可取出的两侧金额。任一侧取整为零时跳过实际结算，本 Phase 的结算额度保留。此检查只覆盖 Pair 销毁。取出后兑换父币的输出为零时，Router 回滚 `INSUFFICIENT_OUTPUT_AMOUNT`，`settleFees` 或包含本次结算的 `withdraw` 整笔回滚。

四项条件均满足时，从 Pair 取回双币并完成结算。

1. 将 `processedFeeLp` 交给 Pair 销毁，记录实际取回的双币数量。
2. 将取回的父币数量计入 `totalParentTokenBurned`。有父币时，按固定路径 `[parentTokenAddress, tokenAddress]` 经 Router 换成社区代币。
3. 取回和换得的社区代币合计为正时一并销毁，随后更新 `totalBurnedToken`。
4. 从手续费 LP 账本扣除 `processedFeeLp`，更新基准。剩余手续费留待下个 Phase。

合约按同笔交易的当前 Pair 储备计算最小兑换输出，截止时间取 `block.timestamp`。交易内的兑换沿用这一报价。跨交易的价格影响由结算量、Phase 限频和池费率约束控制。

实际结算时，Pair、Router、销毁或统计更新任一步失败，整笔回滚。每次只处理一个代币社区。

无质押的有效成员返回零状态；`canWithdraw` 对任意 `tokenAddress` 都返回布尔值、不回滚，未申请或未到期时为 false。历史查询读取不晚于目标 Round 的最近记录，含明确归零记录；尚未开始的未来轮按[时点值口径](00-protocol-model.md#实现约束)回滚 `RoundNotStarted(requestedRound, currentRound)`，不把最近记录当作未来轮的值。Vote 用同一入口按当前 Round 读取治理票上限与加速份额，并自行维护投票快照。

## 治理权、治理票与加速质押

**治理权（governance power）**是流动性质押份额与承诺解锁期的乘积，只统计未申请解锁的仓位（申请解锁当轮起清零）；它决定成员每一轮能投出的票数。成员治理权按下式计算，`govPower` 就是它的轮次账本：

```text
govPower = liquidityShares * promisedWaitingPhases
```

**治理票（votes）**是成员在一轮内用于支持提案的票。Vote 保存本轮已经投出的票数，成员当前的治理权决定本次投票所用的累计上限。

| 量 | 入口（`IStake`） | 口径 |
| --- | --- | --- |
| 成员有效治理权 | `govPower(tokenAddress, round, memberId)` | `liquidityShares × promisedWaitingPhases` 的时点值；申请解锁当轮记 `0`，融合按源→目标搬移 |
| 社区总治理权 | `totalGovPower(tokenAddress, round)` | 该轮全体成员有效治理权之和 = `totalGovPowerAdded(R) − totalGovPowerRemoved(R)`；申请解锁即减记 |

**社区总治理权 ≠ 流动性质押份额总量。** 流动性质押份额总量（`totalStake(tokenAddress)` 的返回项 `totalLiquidityShares`）包含已申请解锁、等待提取的份额；治理权只计未申请解锁的部分。例：成员 A 流动性质押份额 `100`、承诺解锁期 `1` 个阶段、未申请解锁；成员 B 份额 `200` 但已申请解锁。则社区总治理权 `totalGovPower = 100 × 1 = 100`，而流动性质押份额总量 `totalLiquidityShares = 300`——其中 `200` 待解锁、治理权为 `0`；份额要到提取才离开总量，治理权在申请解锁当轮就已扣减。

Vote 每次调用 `vote` 时读取一次当前治理权供整批使用。追加质押、提高承诺解锁期、申请解锁会改变之后的读数，已经投出的票数照原值记录。加速质押本身不产生治理权。

`validBoostShares` 在加速份额变化时更新本轮，无记录的轮次读取最近记录。申请解锁会在当轮将成员有效份额归零，并同步扣减社区的有效总量。待解锁金额仍计入 `boostShares` 及 `totalBoostShares`，提取时才从余额和总余额扣减。治理激励使用 [Vote 的加速快照](06-vote.md#投票和加速快照)。

例：Round 4 记录 50，Round 5 追加 30 后为 80；后续无变动轮次读取 80，不逐轮复制。

`StakeRoundHistory` 统一记账。它同时维护成员治理权、有效加速份额及各自的社区累计增减量，两种数值都能按 Round 查询。

```text
totalGovPower(R)   = totalGovPowerAdded(R)   - totalGovPowerRemoved(R)
totalValidBoostShares(R) = totalValidBoostSharesAdded(R) - totalValidBoostSharesRemoved(R)
```

- 成员口径 `govPower(tokenAddress, round, memberId)` / `validBoostShares(tokenAddress, round, memberId)` 是**时点存量**：用 `RoundHistoryUint256` 做懒继承，每个 Round 只记录发生变更的那一次，未变更的轮次读最近记录，不必逐轮复制。
- 社区口径拆成两个**累计**账本而不是直接存一个总量：`total = added - removed` 因此是结构性的恒等式，不靠维护、也不会漂移。`Added` / `Removed` 各自单调不减，差值恒等于该轮全体成员有效值之和。
- 每轮流量由累计值差分得到：`Added(R) - Added(R-1)`。`Removed` 同理。
- 事件里的 `totalGovPower` / `totalValidBoostShares` 就是这个差值，与查询结果逐条相等。

## 加速激励质押上限

加速质押在存入时检查额度。上限基数 `C` 由社区流动性质押本金、代币已铸造比例和部署因子决定。单人上限另按当时的治理权占比和部署乘数计算。

```text
C(token) = floor(T × totalSupply / MAX_SUPPLY) × 2 × F
m_i      = floor(C × v_i / V) × M
```

- `T = totalLiquidityTokenAmount[token]`：流动性质押中的社区代币本金，不是 LP 份额，也不是 `tokenAmountForLiquidity` 的现货折算。
- 第一个 `2` 是命名常量 `LIQUIDITY_TOKEN_EQUIVALENCE_FACTOR`：Uniswap V2 池内双币价值对等，一份社区代币本金对应池内两侧各一份价值，用它把本金折算成社区代币口径。
- `totalSupply / MAX_SUPPLY` 是已铸造比例；两个值都从 `ILOVE20Token(token)` 读取。
- `F = BOOST_STAKE_SUPPLY_FACTOR`：部署参数，不是字面量。
- `v_i = govPower(token, round, memberId)`，`V = totalGovPower(token, round)`，`round` 为入口当轮。
- `M = BOOST_STAKE_MULTIPLIER`：部署参数，固定配置，不随轮次变化。
- 所有除法向下取整；上限只会因取整而收紧，不会放宽。

**`C` 只是单人上限的基数，不是社区聚合上限。** 入口只校验单人上限 `m_i`：

```text
stakeBoost 通过条件：member.boostShares + amount <= m_i
```

社区层面不设总量校验。取消聚合上限的原因是它会造成先到先得：早期质押者占满额度后，后期成员即使治理权更高也押不进去，而治理权占比本身已经随时间与质押规模变化，聚合上限会把这种变化固化成排队顺序。取消后，各成员的额度之和最大为 `Σ m_i = C × M`，但这是上限之和，不是协议承诺或预分配的总量；实际总量只由成员各自存入多少决定。

`totalBoostShares` 保留为**查询与事件口径**，不再是约束：它继续在 `stakeBoost` 时累加、在 `withdraw` 时扣减，出现在 `BoostStaked` / `StakeWithdrawn` 事件和 `totalStake` 返回值中，供前端与审计读取社区加速本金总额。入口校验不再读取该字段，也不再存在以它为比较对象的错误。

**单调性与收缩。** `totalSupply` 会因手续费结算销毁而下降，`T` 会因成员提取本金而下降，因此 `C` 与 `m_i` 都可能变小，已质押的加速余额可能事后超过新上限。处理方式是**入口校验 + 祖父条款**：不强制减仓、不自动销毁已质押代币，已有头寸保持不变；上限收缩后新的 `stakeBoost` 因 `member.boostShares + amount > m_i` 回滚，直到成员提取、治理权占比回升或已铸造比例回升。可观测口径：此时 `boostStakeCap` 返回 `memberUsed > memberCap`，且任何新存入的 `BoostCapExceeded` 载荷 `allowed = 0`。`MAX_SUPPLY` 由代币构造参数固定为 `immutable`，不会变化。

**公平性残留。** 单人上限按入口当轮的治理权占比计算。后加入者获得治理权会稀释 `v_i / V`，早期成员的 `m_i` 随之下调，但其已存头寸按祖父条款保留，形成「旧头寸超过新额度」的残留；反过来，若某成员在轮内先追加质押、提高治理权再存入，其额度按提高后的占比重算。残留的大小取决于占比变化幅度：占比减半则旧头寸可达新额度的两倍，且这部分超额头寸在提取前持续参与加速分配。协议不强行清算这部分，因为清算需要卖出或扣押成员已存入的代币，属于入口校验之外的新机制。

**查询入口。** `boostStakeCap(tokenAddress, memberId)` 返回 `(memberCap, memberUsed)`，其中 `memberCap = m_i`、`memberUsed` 为该成员已存加速本金，均按当前轮计算；上限基数 `C` 只在合约内部计算，不对外返回（其输入 `T` 仍可由 `liquidityTokenAmount(tokenAddress)` 读取）。成员可在 `stakeBoost` 前读到自己的可用额度；但额度会随本轮治理权占比变化、`totalSupply` 销毁和他人提取而变化，查询只是当时快照。

**量纲与可操纵性。** `T` 取 `_totalLiquidityTokenAmount` 本金台账，入池时增加实际转入的社区代币数量，提取时按扣减前的 `totalLiquidityShares` 扣除 `floor(liquidityShares × T / totalLiquidityShares)`，再扣减份额总量，与可提取 LP 的份额口径一致。选择本金而非 `tokenAmountForLiquidity`（`withdrawableLp × reserveToken / effectiveSupply`）的原因：后者读 Pair 现货储备，可被捐赠 + `sync`、闪电贷或价格波动移动；本金台账只由协议自己的入池/提取写入，不受外部转账影响。代价是本金按入池时数量记账，不随池价重估。

**释放时点。** `unstake` 只把有效加速份额清零，不减少 `totalBoostShares`；`withdraw` 真正归还代币时才减少。由于聚合字段不再参与校验，这一差异只影响查询口径，不影响任何人的可用额度。`mergeStake` 保持社区有效加速份额总量。仅当源带加速余额且目标合并前非空（有流动性质押或有加速余额）时，才在融合完成后按目标的新的治理权占比重算 `m_target` 并校验目标余额；目标为空仓时豁免，因为那只是同一份加速换了持有身份，不构成新存入，合并后该仓位随即处于祖父状态。该检查是防御性的：命中意味着合并后的合计超过按新的治理权占比算出的额度，至少一方在合并前已超限。

## 解锁与提取

1. 当前 NFT 持有人申请统一解锁，记录申请 Phase 和承诺等待期，立即清零治理权，禁止追加及融合。**本 Round 已推举或已投票的成员不得申请解锁**：解锁只清零当前治理权，撤不回已经计入本轮的票，放行等于让同一份质押资产在本轮既投票又退出。该限制与融合对源成员的「本轮已使用治理权」检查同口径，只作用于当前治理 Round，上一 Round 用过治理权的成员在新一轮可以解锁。
2. 满足 `currentPhase > unlockRequestPhase + promisedWaitingPhases` 后，当前持有人一次提取 LP 对应双币和加速代币；不能分别解锁、分别提取。等待期按「申请 Phase 之后再等满 `promisedWaitingPhases` 个完整 Phase」计量，与旧 `LOVE20Stake.withdraw` 同口径：申请轮加 `promisedWaitingPhases` 的那一个 Phase 仍然太早，例如在 Phase 100 申请、承诺 `1` 时，Phase 102 起才可提取。
3. NFT 转移不重置等待期，不限制解锁中的 NFT 转移。查询应返回申请 Phase、承诺等待期和是否可提取，任何人可按社区和成员查询。

质押查询用当前 Pair 快照预览重分类后的社区可提取 LP。`memberStake` 先按成员份额折算成员的可提取 LP，再用同一快照的两侧储备和 `effectiveSupply` 折算双币金额。两步分别向下取整。`totalStake` 直接用社区的全部可提取 LP 折算。缺少 Pair 或 `effectiveSupply` 为零时，双币金额为零。社区流动性质押总份额为零时，`memberStake` 的双币金额也为零。

提取先按原规则结算手续费，再以 `floor(liquidityShares * lastWithdrawableLp / totalLiquidityShares)` 折算 LP。结果为零时跳过 LP 转账与 Pair 销毁，仍归还全部加速代币、扣减成员及社区份额并清理头寸；`StakeWithdrawn` 的双币数量为零。退出者放弃不足一个 LP 最小单位的尾差，零额提取不扣减可提取 LP 总账，余量由剩余份额承接。LP 非零时，只有两侧产出都非零（`lpAmount * reserve_i >= effectiveSupply`，`i` 取两币）才转入 Pair 并销毁；否则 `pair.burn` 会因一侧取整为零而回滚，而 `withdraw` 是原子的、加速代币返还排在其后，整笔头寸（本金与 boost）将永久锁死。因此「非零但不可烧」时 LP 原样转给提取者：不转入 Pair、不销毁，`StakeWithdrawn` 的双币数量为零，份额与可提取 LP 总账照常扣减，LP 转出同时由 `StakeWithdrawn.withdrawableLpBurned`/`withdrawableLpToMember` 记录，Pair 代币的 Transfer 仍可作标准审计；提取人持 LP 自行退出 Pair，这是协议唯一的直接 LP 出口，仅在销毁会回滚时启用。LP 转出不改变 `pairTotalSupply`，手续费分类与基线照常重算，不受影响。手续费结算或后续资产交付失败仍整笔回滚。

## 融合

用于同一社区质押的单向转移，可支持 NFT 场外交易：

- 源和目标不同且已存在；调用者必须持有源，不要求持有目标。
- 任一方待解锁时拒绝；源在当前治理 Round 已使用过治理权时拒绝，目标已使用过治理权不阻止融合。
- 空目标（`liquidityShares == 0 && boostShares == 0`）继承源等待期。非空目标等待期短于源则拒绝，否则保持目标等待期。
- 源全部流动性质押份额和加速份额并入目标，源当前质押清零。目标原资产不得减少，历史投票和激励不回写。
- 目标本轮已投票仍可接收：融合只增加目标的流动性质押份额，按 `liquidityShares × promisedWaitingPhases` 重算后表现为治理权增量，与该成员自己追加质押产生的增量等价，可继续用这部分增量投票。
- 源本轮已推举或已投票则禁止融合：推举或投票都视为使用治理权，融合会让同一份质押资产在本轮转移后再次使用。
- 下一 Round 不沿用上一轮的治理权使用记录，融合仍需满足来源仓位的融合等待期。Submit 会先完成推举状态写入，再执行创建回调，回调不能绕过该限制。
- 融合后按目标份额正常提取双币和加速代币；解锁中的成员需完成提取后才可再次融合。
- **首次获取治理权的 Round**：目标在融合前没有流动性质押（空仓或只有加速余额）时，目标记本次融合所在 Round；目标已有流动性质押时保留其原有更早的 Round。源被清空，其成员级标记随记录一并归零。社区级标记不受融合影响。

## 拒绝条件与错误

各入口以本文所列顺序校验，先命中的条件先回滚。默认顺序与例外要求见[错误规范](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/error-standards.md#五失败契约)。`increasePromisedWaitingPhases`、`unstake`、`withdraw` 和 `mergeStake` 的来源侧要求调用者持有对应的 NFT。`stakeLiquidity`、`stakeBoost` 和 `mergeStake` 的目标侧只通过 `ownerOf` 确认成员身份存在。`memberId` 为 `0` 或 NFT 不存在时透传 `MemberNFT.ownerOf` 的 `ERC721NonexistentToken`。不持有已存在的 NFT 时，需持有才能调用的入口回滚 `NotMemberOwner`。ERC20 标准错误由 LOVE20Token 透传，`SafeERC20FailedOperation` 来自 `SafeERC20`。Stake 自有错误定义见 [`IStake.sol`](../../src/interfaces/IStake.sol)。

`stakeLiquidity`、`stakeBoost` 和 `withdraw` 都先检查调用者提供的交易截止时间 `deadline`。当 `block.timestamp > deadline` 时回滚 `DeadlineExpired(deadline)`。时间戳等于 `deadline` 时继续校验。

`tokenAddress` 的有效性统一由 `ILaunch(LAUNCH_ADDRESS).isLOVE20Token(tokenAddress)` 判定；未由 Launch 登记的地址即使实现了 `PARENT_TOKEN_ADDRESS()` 也无效，回滚 `TokenNotRegistered(tokenAddress)`。需要 Pair 的入口再判 `pairAddress[tokenAddress]` 为零地址，回滚 `PairMissing(tokenAddress)`。

### 构造函数

构造函数按下列顺序校验 DEX 费率。`DeployCore` 在广播前检查同样的费率约束，并核对 Router 和 Factory 的代码及对应关系、`promisedWaitingPhasesMin > 0`、`promisedWaitingPhasesMin <= promisedWaitingPhasesMax`、`0 < feeSettlementRatio <= MAX_FEE_SETTLEMENT_RATIO`（`2.5e15`），以及两个加速质押因子都大于零。六个依赖地址的代码和 `LIQUIDITY_TOKEN_EQUIVALENCE_FACTOR == 2` 由 `DeployCore` 在部署后核对。`21_check.sh` 独立复核部署结果。

| 顺序 | 条件 | 回滚错误 |
| --- | --- | --- |
| 1 | `swapFeeForLpRatio == 0` | `ZeroLpFeeRatio()` |
| 2 | `swapFeeForProtocolRatio >= swapFeeForLpRatio` | `ProtocolFeeRatioNotBelowLpRatio` |
| 3 | `swapFeeForLpRatio + swapFeeForProtocolRatio >= 1e18` | `SwapFeeRatiosConsumeTheWholeAmount` |

第 3 步使用受检加法。若输入使加法超出 `uint256` 范围，计算和时会回滚 `Panic(0x11)`。

### `stakeLiquidity`

**鉴权：只校验 `memberId` 存在，不要求调用者持有该 NFT**（[无许可增项](01-common-rules.md#无许可增项)）。本入口没有调用者限制，因此不存在鉴权行；`ownerOf(memberId)` 的判定落在「存在性」层。

| 顺序 | 层 | 条件 | 回滚错误 |
| --- | --- | --- | --- |
| 1 | 参数 | `block.timestamp > deadline` | `DeadlineExpired(deadline)` |
| 2 | 参数 | `tokenAmount` 为零 | `ZeroTokenAmount()` |
| 3 | 参数 | `parentTokenAmount` 为零 | `ZeroParentTokenAmount()` |
| 4 | 参数 | `promisedWaitingPhases` 不在 `[PROMISED_WAITING_PHASES_MIN, PROMISED_WAITING_PHASES_MAX]` 范围 | `InvalidPromisedWaitingPhases(promisedWaitingPhases, PROMISED_WAITING_PHASES_MIN, PROMISED_WAITING_PHASES_MAX)` |
| 5 | 存在性 | `memberId` 不存在（含 `0`） | MemberNFT 的标准错误（`ownerOf` 回滚 `ERC721NonexistentToken`） |
| 6 | 存在性 | `tokenAddress` 未由 Launch 登记 | `TokenNotRegistered(tokenAddress)` |
| 7 | 存在性 | 首次质押时 Pair 为零地址 | `PairMissing(tokenAddress)` |
| 8 | 业务 | 当前 Phase 为 `0` | `StakeNotStarted()` |
| 9 | 业务 | 已申请解锁 | `UnstakeAlreadyRequested(tokenAddress, memberId)` |
| 10 | 业务 | 调用者非持有人，`member.promisedWaitingPhases != 0`（该记录被写过），且入参不等于已有值（上调下调都算） | `PromisedWaitingPhasesRewritten(tokenAddress, memberId, promisedWaitingPhases, member.promisedWaitingPhases)` |
| 11 | 业务 | `promisedWaitingPhases` 小于已有值（对所有人生效，含持有人） | `PromisedWaitingPhasesDecreased(promisedWaitingPhases, member.promisedWaitingPhases)` |
| 12 | 业务 | Pair 铸出的 LP 数量为零 | `ZeroLiquidityMinted()` |

参数校验通过后才查成员身份。成员身份由 ERC721Enumerable 公开枚举，任何人都可以为已存在的成员增加质押。

首次质押时读取 Factory 登记的 Pair 并保存，找不到即回滚 `PairMissing`。

先检查调用者是否可以改写等待期，再检查改动方向。非持有人下调已记录的等待期时优先回滚 `PromisedWaitingPhasesRewritten`。`PromisedWaitingPhasesDecreased` 适用于所有调用者，防止按新旧等待期计算 `govPowerAdded` 时下溢。第三方能否指定等待期由 `member.promisedWaitingPhases` 决定。该值为 `0` 时尚未记录等待期，可以在允许范围内指定。已经记录时必须沿用原值。`DeployCore` 在广播前校验 `PROMISED_WAITING_PHASES_MIN > 0`。

**「空仓位」的判据是份额而非等待期**：`liquidityShares == 0 && boostShares == 0`，**不是** `promisedWaitingPhases == 0`。两者在当前实现里等价，因为成员记录只在 `withdraw`（整个 `delete`）与 `mergeStake` 的源侧（同样 `delete`）被清空，而 `_creditLiquidity` 写入等待期时必然同时写入至少一份份额：份额公式 `floor(totalLiquidityShares × lpMinted / lastWithdrawableLp)` 的下界由不变量 `lastWithdrawableLp <= totalLiquidityShares` 保证，该不变量又由「两者在 `_creditLiquidity` 同步增长、重分类只降低 `lastWithdrawableLp`」归纳成立，因此 `liquiditySharesAdded >= lpMinted > 0`（`lpMinted == 0` 已回滚 `ZeroLiquidityMinted()`）。按份额判定是**承重**的：若哪天份额增量可以取整为零，一笔 dust 质押就会把等待期写到一条空记录上，钉死真实持有人首次质押的等待期。该等价性由 `StakeInvariant.t.sol` 的 `invariant_EmptyPositionHasNoWaitingPeriod` 与 `invariant_WithdrawableLpNeverExceedsShareTotal` 守护。

经 `LOVE20Hub` 追加已记录等待期的质押时，必须沿用 `memberStake(tokenAddress, memberId)` 返回的 `promisedWaitingPhases`。Hub 在调用 Stake 前检查该约束，失败回滚 `PromisedWaitingPhasesMismatch`。首次建立仓位可在允许范围内指定等待期。NFT 当前持有人可直接调用 `increasePromisedWaitingPhases`，也可以在直接调用 `stakeLiquidity` 或 `stakeBoost` 时提高等待期。

本入口按储备比例折算实际入池量，未使用的部分留在调用者手里。外围调用者可通过 Hub 的最小新增份额约束控制到账结果。

### `stakeBoost`

**鉴权：只校验 `memberId` 存在，不要求调用者持有该 NFT**（同 `stakeLiquidity`，见[无许可增项](01-common-rules.md#无许可增项)）。

| 顺序 | 层 | 条件 | 回滚错误 |
| --- | --- | --- | --- |
| 1 | 参数 | `block.timestamp > deadline` | `DeadlineExpired(deadline)` |
| 2 | 参数 | `boostAmount` 为零 | `ZeroBoostAmount()` |
| 3 | 参数 | `promisedWaitingPhases` 不在 `[PROMISED_WAITING_PHASES_MIN, PROMISED_WAITING_PHASES_MAX]` 范围 | `InvalidPromisedWaitingPhases(promisedWaitingPhases, PROMISED_WAITING_PHASES_MIN, PROMISED_WAITING_PHASES_MAX)` |
| 4 | 存在性 | `memberId` 不存在（含 `0`） | MemberNFT 的标准错误（`ownerOf` 回滚 `ERC721NonexistentToken`） |
| 5 | 存在性 | `tokenAddress` 未由 Launch 登记 | `TokenNotRegistered(tokenAddress)` |
| 6 | 业务 | 当前 Phase 为 `0` | `StakeNotStarted()` |
| 7 | 业务 | 已申请解锁 | `UnstakeAlreadyRequested(tokenAddress, memberId)` |
| 8 | 业务 | 无流动性质押 | `NoStakedLiquidity(tokenAddress, memberId)` |
| 9 | 业务 | 调用者非持有人，`member.promisedWaitingPhases != 0`，且入参不等于已有值（上调下调都算） | `PromisedWaitingPhasesRewritten(tokenAddress, memberId, promisedWaitingPhases, member.promisedWaitingPhases)` |
| 10 | 业务 | `promisedWaitingPhases` 小于已有值（对所有人生效，含持有人） | `PromisedWaitingPhasesDecreased(promisedWaitingPhases, member.promisedWaitingPhases)` |
| 11 | 业务 | 追加后超过该成员的单人上限 `m_i` | `BoostCapExceeded(tokenAddress, memberId, boostAmount, memberRemaining)` |

和 `stakeLiquidity` 一样，先校验参数，再确认成员身份存在。`stakeBoost` 要求已有流动性质押，此时已记录等待期，第三方只能沿用该值。

单人上限在同一轮按当前 `T`、`totalSupply / MAX_SUPPLY`、`v_i / V` 现算。`memberRemaining` 是当前剩余额度，已超限的祖父头寸对应 `0`。

### `increasePromisedWaitingPhases`

鉴权通过后先确认代币社区已登记，再判断请求的等待期是否合法。这个顺序保留了既有调用方在两项同时失败时收到的 `TokenNotRegistered`。

| 顺序 | 条件 | 回滚错误 |
| --- | --- | --- |
| 1 | `memberId` 不存在（含 `0`） | MemberNFT 的 `ERC721NonexistentToken` |
| 2 | 调用者不持有指定 `memberId` 的 NFT | `NotMemberOwner(memberId)` |
| 3 | `tokenAddress` 未由 Launch 登记 | `TokenNotRegistered(tokenAddress)` |
| 4 | `promisedWaitingPhases` 超出 `[PROMISED_WAITING_PHASES_MIN, PROMISED_WAITING_PHASES_MAX]` | `InvalidPromisedWaitingPhases` |
| 5 | 已申请解锁 | `UnstakeAlreadyRequested(tokenAddress, memberId)` |
| 6 | 无流动性质押 | `NoStakedLiquidity(tokenAddress, memberId)` |
| 7 | `promisedWaitingPhases` 小于已有值 | `PromisedWaitingPhasesDecreased` |
| 8 | 当前 Phase 为 `0` | `StakeNotStarted()` |

本入口保留等值请求的既有行为，属于[写语义的兼容性例外](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/error-standards.md#六写语义)。传入原等待期且全部校验通过时返回 `0`，以零增量记录当轮成员治理权和社区累计增加量，并发出 `govPowerAdded = 0` 的 `PromisedWaitingPhasesIncreased`。

### `unstake`

| 顺序 | 条件 | 回滚错误 |
| --- | --- | --- |
| 1 | 调用者不持有指定 `memberId` 的 NFT | `NotMemberOwner(memberId)` |
| 2 | `tokenAddress` 未由 Launch 登记 | `TokenNotRegistered(tokenAddress)` |
| 3 | 已申请解锁 | `UnstakeAlreadyRequested(tokenAddress, memberId)` |
| 4 | 无流动性质押 | `NoStakedLiquidity(tokenAddress, memberId)` |
| 5 | 本 Round 已推举或已投票 | `GovPowerUsed(tokenAddress, round, memberId)` |

### `withdraw`

先检查截止时间，通过后再查成员身份和持有人。过期判断只读取调用者提供的 `deadline` 与公开区块时间戳，提前判断可省去一次 NFT 持有人查询。此顺序按[错误规范 §五](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/error-standards.md#五失败契约)登记为例外。

| 顺序 | 条件 | 回滚错误 |
| --- | --- | --- |
| 1 | `block.timestamp > deadline` | `DeadlineExpired(deadline)` |
| 2 | `memberId` 不存在（含 `0`） | MemberNFT 的 `ERC721NonexistentToken` |
| 3 | 调用者不持有指定 `memberId` 的 NFT | `NotMemberOwner(memberId)` |
| 4 | `tokenAddress` 未由 Launch 登记 | `TokenNotRegistered(tokenAddress)` |
| 5 | Pair 为零地址 | `PairMissing(tokenAddress)` |
| 6 | 未申请解锁 | `UnstakeNotRequested(tokenAddress, memberId)` |
| 7 | 无流动性质押 | `NoStakedLiquidity(tokenAddress, memberId)` |
| 8 | 当前 Phase 不大于 `unlockRequestPhase + promisedWaitingPhases` | `UnlockRoundNotReached(currentRound, unlockRequestPhase + promisedWaitingPhases)` |

### `mergeStake`

| 顺序 | 条件 | 回滚错误 |
| --- | --- | --- |
| 1 | 调用者不持有源 `memberId` 的 NFT | `NotMemberOwner(sourceMemberId)` |
| 2 | 源与目标相同 | `SourceEqualsTarget(sourceMemberId)` |
| 3 | `tokenAddress` 未由 Launch 登记 | `TokenNotRegistered(tokenAddress)` |
| 4 | 目标 `memberId` 不存在（含 `0`） | MemberNFT 的标准错误（`ownerOf` 回滚 `ERC721NonexistentToken`） |
| 5 | 源已申请解锁 | `UnstakeAlreadyRequested(tokenAddress, sourceMemberId)` |
| 6 | 目标已申请解锁 | `UnstakeAlreadyRequested(tokenAddress, targetMemberId)` |
| 7 | 源无流动性质押 | `NoStakedLiquidity(tokenAddress, sourceMemberId)` |
| 8 | 源在当前治理 Round 已使用过治理权（已推举或已投票） | `GovPowerUsed(tokenAddress, round, sourceMemberId)` |
| 9 | 当前轮尚未超过来源仓位的 `lastMajorStakeRound + promisedWaitingPhases` | `MergeWaitingPeriodNotElapsed` |
| 10 | 目标非空且其 `promisedWaitingPhases` 短于源 | `TargetPromisedWaitingPhasesTooShort(target.promisedWaitingPhases, source.promisedWaitingPhases)` |
| 11 | 源有加速余额，目标融合前非空且融合后加速余额超过按新治理权占比计算的 `m_target` | `BoostCapExceeded(tokenAddress, targetMemberId, targetBoostShares, targetCap)` |

第 11 行是防御性检查。目标为空仓时承接来源仓位，原有加速额度超限也可融合，后续新增加速质押仍受上限约束。目标已有仓位且源带加速时，按融合后目标的治理权占比计算 `memberCap` 并校验。融合只在成员间移动加速份额，这一校验只在至少一方融合前已超限时命中。

### `settleFees`

| 顺序 | 条件 | 回滚错误 |
| --- | --- | --- |
| 1 | `tokenAddress` 未由 Launch 登记 | `TokenNotRegistered(tokenAddress)` |
| 2 | Pair 为零地址 | `PairMissing(tokenAddress)` |

任何人都可调用。每次先重分类，再按[手续费结算条件](#手续费结算与销毁)判断是否实际结算。

## 事件

事件签名以 [`IStake.sol`](../../src/interfaces/IStake.sol) 为准。`totalLiquidityShares` 和 `totalBoostShares` 对应 `totalStake` 中的同名字段。事件携带的 `totalGovPower` 和 `totalValidBoostShares` 是该笔操作后社区的轮次值，分别对应 Stake 的同名查询。`PromisedWaitingPhasesIncreased` 沿用增量载荷，按事件顺序将 `govPowerAdded` 加到上一个社区总治理权即可对账。费用 LP 与可提取 LP 的事件也携带各自的后置总量。

| 事件 | 触发入口 | 字段 |
| --- | --- | --- |
| `LiquidityStaked` | `stakeLiquidity` | `caller` 是直接调用者 `msg.sender`（单笔交易涉及多层合约调用时日志只带发日志的合约地址、`tx.from` 只有顶层 EOA，中间调用者需 `debug_traceTransaction` 才能还原）；`memberOwner` 是 `ownerOf(memberId)` 在本次写入时点的快照；三者（`caller` / `memberOwner` / `tx.from`）比对即可判「本人直接质押 / 本人经 Hub / 第三方代付」。`tokenAmount`/`parentTokenAmount` 为折算后实际入池量（折算剩余从不进入 Stake，故不出现）；`promisedWaitingPhases` 为写入后的新值，`prevPromisedWaitingPhases` 为写入前的旧值（首次质押为 `0`）；`govPowerAdded` = `(旧份额 + 新份额) × promisedWaitingPhases − 旧治理权`；`liquiditySharesAdded`/`liquidityShares` 为本次新增份额与成员后置份额；`totalLiquidityShares`/`totalGovPower` 为社区后置总量；`totalWithdrawableLp` 为加入本次 LP 后的后置可提取 LP 账本。**成员后置治理权不单独成字段**：它恒等于本 payload 内的 `liquidityShares × promisedWaitingPhases`（`Stake._govPowerOf` 的实现），属[事件规范 §6.9](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/event-standards.md#69-派生缓存) 的派生缓存，携带即冗余；`BoostStaked` 不同——它的 payload 里没有 `liquidityShares`，`govPower` 不可推导，因此保留。该字段的删除同时受非 `via_ir` 的代码生成上限约束：3 个 indexed 加 13 个 payload 参数（共 16 个）在仓库锁定的 solc 0.8.37 + `optimizer_runs = 200` 下必然 `Stack too deep`，15 个才可通过；[开发规范 §3.1](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/dev-standards.md#31-工具链) 明令不使用 `via_ir`、遇此错误优先重构，因此该字段不能保留。 |
| `BoostStaked` | `stakeBoost` | `caller` / `memberOwner` / `prevPromisedWaitingPhases` 与 `LiquidityStaked` 同义同口径。`boostAmount` 为本次转入的加速代币数量，同时也是本次份额增量（1:1，不再重复成 `boostSharesAdded`）；`govPowerAdded` 仅在等待期提升时为正；`boostShares` 为成员后置**余额**；`totalBoostShares` 为社区余额合计；`totalValidBoostShares` 为 `round` 当轮有效加速份额合计；`totalGovPower` 为社区后置治理权总量；`govPower` 为**写入后成员治理权**（`= 旧治理权 + govPowerAdded`，即更新后的 `liquidityShares × promisedWaitingPhases`）。该字段不可省略：`BoostStaked` 的 payload 不含 `liquidityShares`，成员治理权无法由其他字段推导；社区后置总量看 `totalGovPower` |
| `PromisedWaitingPhasesIncreased` | `increasePromisedWaitingPhases` | `previous` 与 `promisedWaitingPhases` 分别为旧值和新值。社区与成员治理权均增加 `govPowerAdded`。 |
| `Unstaked` | `unstake` | `round` 同时是本次写入的 `unlockRequestPhase`；`govPowerRemoved` 为扣除的治理权（社区总量同步减该值）；`liquidityShares`/`boostShares` 为成员仍保留的余额；`totalValidBoostShares` 为扣减后当轮有效加速份额合计；`totalGovPower` 为扣减后社区治理权总量 |
| `StakeWithdrawn` | `withdraw` | `tokenAmountForLiquidity`/`parentTokenAmountForLiquidity` 为销毁 LP 取回的双币数量；`boostShares` 为归还的加速代币；`withdrawableLpBurned` 与 `withdrawableLpToMember` **互斥**，二者之和等于本次折算出的 LP `floor(liquidityShares × lastWithdrawableLp / totalLiquidityShares)`——`liquidityShares` 是份额，与 LP 不同量纲，不能直接与这两个字段相加；`withdrawableLpBurned` 是可提取 LP 账本中真正烧成双币返还成员的部分，`withdrawableLpToMember` 是「非零但不可烧」时原样交给成员的那一支；`totalWithdrawableLp` 为扣减后的后置账本 |
| `FeesSettled` | `settleFees`、`withdraw` 的结算段 | `feeLpBurned` 为本次销毁的费用 LP；`tokenBurned` 为社区代币销毁量（含父币换得的部分），`parentTokenBurned` 为换币前的父币数量；`totalBurnedToken`/`totalParentTokenBurned` 为社区累计销毁量；`totalFeeLp` 为扣减后的后置费用账本 |
| `FeeReclassified` | `settleFees`、`withdraw` 的结算段、`stakeLiquidity` 的重分类段 | `feeLpAdded` 为本次转入手续费账本的 LP，`withdrawableLpRemoved` 为可提取 LP 的等量减少（`totalLp` 守恒，二者恒等，见恒等对登记）；`totalFeeLp`/`totalWithdrawableLp` 为后置总账；`sqrtKOfLp` 为重分类后的基线（同一交易内若随后增减流动性或销毁，会再次刷新）；`pairTotalSupply` 为重分类时的 LP 总供应。仅在 √K 增长时发射；`sqrtKOfLp` 是重分类时点快照，不作为折叠来源，`lastSqrtKOfLp` 仍由 Pair `Sync` + `totalLp` 派生 |
| `StakesMerged` | `mergeStake` | `*Merged` 为源侧迁出的份额；`target*` 为目标的后置状态；`prevSource*` 为**融合前**源成员的状态——融合后源被清空、等同于从未质押，因此这两个字段是旧值而非现状，`prevSourceGovPower` = `liquiditySharesMerged × prevSourcePromisedWaitingPhases`；`totalGovPower` 为社区后置治理权总量 |

事件里成员级**没有**单独的有效加速份额字段（查询侧有 `validBoostShares`）：`BoostStaked`、`StakesMerged`、`StakeWithdrawn` 三个时点上 `boostShares` 本身就是有效值（未申请解锁的成员，余额与当轮有效份额相等），而 `Unstaked` 之后有效值恒为 `0`，由事件名承载——另设字段只会是恒等对或常量。全局侧则相反：`totalBoostShares`（余额合计，提取才减）与 `totalValidBoostShares`（当轮有效合计，申请解锁即减）会在「已申请解锁、尚未提取」的成员上分叉，两者必须并存；加速质押的业务趋势以 `totalValidBoostShares` 为准，而不是滞后的 `totalBoostShares`；成员级同理，趋势看 `validBoostShares(tokenAddress, round, memberId)`，而不是 `boostShares`。两个 `valid*` 值都能直接查询，事件里的总量与查询结果必须逐条相等。

`StakeWithdrawn` 不携带 `totalGovPower`：治理权在 `unstake` 已清零，提取不再改变它，重复携带属于复述未变化字段。

`LiquidityStaked`、`BoostStaked` 和 `PromisedWaitingPhasesIncreased` 都记录等待期的新旧值。融合后源仓位清空，目标为空仓时承接源等待期，已有仓位时沿用目标自己的等待期。`StakesMerged` 记录源侧旧值和目标侧新值。

`caller` / `memberOwner` 只在 `LiquidityStaked` / `BoostStaked` 上：这两个入口现在允许任何人调用，链下必须能区分「本人直接质押 / 本人经 Hub / 第三方代付」；`unstake` / `withdraw` / `mergeStake` 的源侧仍然要求 `ownerOf(msg.sender)`，归属由鉴权与 `memberId` 唯一确定，不需要快照。

`withdrawableLpBurned` 与 `feeLpBurned` 都调用 `pair.burn`，但分属两个账本：前者是可提取 LP 账本中被烧成双币返还成员的部分，后者是手续费账本中被销毁的部分（父币先换成社区代币再销毁）；`StakeWithdrawn` 不报告手续费 LP，手续费 LP 只在同一笔交易更早的 `FeesSettled` 中。

## 实现约束

事件与错误定义见 [`IStake.sol`](../../src/interfaces/IStake.sol)。

- 当前质押余额为 `0` 就表示没有质押；只有 RoundHistory 的历史查询需要区分”本轮没有记录”和”本轮明确归零”，直接沿用旧 RoundHistory 的显式记录语义，不新增额外布尔状态。
- 流动性写操作先按条件表顺序完成鉴权、参数与存在性校验——校验自身允许读取 Factory、代币合约与 MemberNFT 的只读接口——**再发起会改变资产或记账的外部调用**（转入代币、向 Pair 铸出或退出 LP、经 Router 换币），并以这些调用实际返回的数量记账；不设重入锁，一致性由这一顺序保证（与 [通用规则](01-common-rules.md#部署与安全)的检查—更新—交互顺序的差别在此）。读取 Pair 状态，在任何除法前处理 `pairTotalSupply == 0`、`currentSqrtKOfLp == 0` 和基准未增长；需要 Router、Pair 或 ERC20 调用时，以外部调用成功返回的实际数量计算并更新 `lastWithdrawableLp`、`lastFeeLp`、`lastSqrtKOfLp`、成员份额和社区总份额。任一步失败全部回滚。BSC 不使用 SL/ST 凭证，所有份额和可提取 LP 直接存入 Stake。
- 「不设重入锁」的前提是**所有外部调用的接收方都不触发回调**：`tokenAddress` 只能是 Launch 创建的标准 `LOVE20Token`，Pair 是标准 UniswapV2Pair，Router 是部署期固定的可信合约，三者的转账与 `mint`/`burn`/`swap` 都不回调发起方。`withdraw` 在发起任何外部调用之前先 `delete` 成员记录（等待期、流动性质押份额、加速份额已先读入内存），因此即使存在回调也无法二次提取同一份份额。若将来引入带接收回调的代币标准或替换 Pair 实现，必须先恢复重入锁或补齐完整 CEI。
- 手续费结算失败（Pair 取回、Router 兑换、销毁或统计更新任一失败）时整笔结算回滚；提取本金前自动结算手续费，手续费结算失败则提取也回滚。
- 空目标沿用本文件的等待期继承例外；`MemberStake` 和 `TotalStake` 结构体仅用于内部存储，不作为查询返回格式。
- `memberId == 0` 与不存在的 `memberId` 同走 `MemberNFT.ownerOf`，由 OpenZeppelin 抛出 `ERC721NonexistentToken`；Stake 不声明 `InvalidMemberId()`，与 `Launch` 的既有实现一致。
- `increasePromisedWaitingPhases`、`unstake`、`withdraw` 和 `mergeStake` 的源侧用 `onlyMemberOwner` 要求调用者持有对应 NFT。`stakeLiquidity`、`stakeBoost` 与 `mergeStake` 的目标侧在函数体内用 `ownerOf` 确认成员存在。两个增押入口还使用持有人地址校验等待期并记录事件。按[开发规范 §5.5](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/dev-standards.md#55-调用者校验)将入口鉴权保持在 modifier 中，成员存在性和等待期改写属于各入口的业务校验。
- **第三方增押的等待期约束在写入前判断**。调用者不是该 `memberId` 的 NFT 持有人且 `member.promisedWaitingPhases != 0` 时，入参必须等于已记录的等待期，否则回滚 `PromisedWaitingPhasesRewritten`。通过该检查后再检查是否下调等待期，下调回滚 `PromisedWaitingPhasesDecreased`。融合是否为空按目标持有的两类份额判断。
- 治理权的**原始乘积**为 `liquidityShares × promisedWaitingPhases`，只用于在写点计算增量；对外可查的是轮次账本 `govPower(round, memberId)`，申请解锁当轮记 `0`。`stakeLiquidity`、`stakeBoost` 提升等待期、`increasePromisedWaitingPhases`、`unstake` 和 `mergeStake` 的写入必须同时更新成员账本与社区的 `Added` / `Removed`，使 `totalGovPower(round)` 恒等于该轮全体成员 `govPower` 之和。加速份额同构，但**只在社区净额变化时**写社区账本：`mergeStake` 的加速搬迁只在成员之间移动，净额为零，不写 `Added` / `Removed`。
- `memberStake()` 和 `totalStake()` 返回的 `tokenAmountForLiquidity` / `parentTokenAmountForLiquidity` 以及 `withdrawableLp` / `feeLp` 都是查询时根据当前 Pair 状态现算的值，不是直接读取存储的历史基准。加速上限不读这些现算值，只读本金台账 `_totalLiquidityTokenAmount`。
- `memberStake(tokenAddress, memberId)` 返回 `(liquidityShares, boostShares, promisedWaitingPhases, unlockRequestPhase, tokenAmountForLiquidity, parentTokenAmountForLiquidity, firstGovPowerRound)`，`totalStake(tokenAddress)` 返回 `(totalLiquidityShares, totalLp, withdrawableLp, feeLp, totalBoostShares, tokenAmountForLiquidity, parentTokenAmountForLiquidity, firstGovPowerRound)`。两个 `firstGovPowerRound` 的口径见[状态](#状态)表：成员级随 `withdraw` 归零、社区级永不重置。两者都**不**由 `stakeBoost` 写入——加速质押本身不产生治理权，也不改变流动性质押份额。
- 加速份额不提供「哪些 Round 发生过变更」的链上枚举：该轮次集合完全可由 `BoostStaked`/`Unstaked`/`StakesMerged` 的 `round` 折叠得到，属派生缓存（事件规范 §6.9），不再单独开分页查询。

验收见 [Core 验收](09-testing.md)。
