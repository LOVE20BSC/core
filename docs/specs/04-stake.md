# Stake

Stake 记录每个社区 Token、成员身份的流动性质押和加速质押。用户不领取代表质押份额的 ERC-20 凭证；成员的份额、解锁状态和治理权由 Core 账本记录。每个社区仅接受 Launch 登记的 Token，并使用 Launch 创建或复用的 Token/父币 Pair。

## 流动性质押与治理权

流动性质押由社区 Token 与其固定父币组成。调用者提供两侧期望数量。Pair 两侧储备均非零时，Stake 先计算：

```text
parentOptimal = floor(tokenDesired * reserveParent / reserveToken)
tokenOptimal = floor(parentDesired * reserveToken / reserveParent)
```

若 `parentOptimal <= parentDesired`，以 `(tokenDesired, parentOptimal)` 入池；否则以 `(tokenOptimal, parentDesired)` 入池。任一储备为零时采用两侧期望量。未采用的剩余数量不会从调用者转出。Pair 返回的 LP 由 Stake 持有，并按内部流动性质押份额记至目标 `memberId`。两侧实际转入量必须精确等于请求转入量；零输入或 LP 铸造结果为零时回滚。

内部份额按本次新增 LP 和已有可提取 LP 的比例计算：

```text
sharesAdded = totalShares == 0 or withdrawableLpBefore == 0
    ? lpMinted
    : floor(totalShares * lpMinted / withdrawableLpBefore)
```

LP 份额铸造前先按现有池状态重分类费用 LP，再用重分类后的 `withdrawableLpBefore` 计算新增份额。比值、金额和份额计算均为整数向下取整。

治理权只由流动性质押份额与承诺解锁期决定：

```text
govPower = liquidityShares * promisedWaitingPhases
```

治理权按社区、成员身份和治理轮记录。增加流动性质押、延长承诺期、申请解锁、放弃流动性质押或融合时，立即更新当轮治理权。无变化的轮次沿用最近记录。尚未开始的未来轮次查询不能返回旧轮值。

任何地址可以为已存在的成员身份增加流动性质押或加速质押，资金由调用者支付。第三方增押不能改写成员已有的承诺解锁期：已有非零期限必须原样沿用；首次建立期限时，出资人可在配置范围内选择。只有 NFT 当前所有者可以主动延长承诺期，不能缩短。

承诺期限配置范围须满足 `0 < PROMISED_WAITING_PHASES_MIN <= PROMISED_WAITING_PHASES_MAX`；实际期限由网络部署参数固定范围。

## 池增值与手续费

Stake 将所持 LP 分为成员可提取 LP 和社区费用 LP。流动性质押增减、费用结算及查询都会依据 Pair 状态重分类。若纳入账本的 LP 对应 `sqrt(reserveToken * reserveParent)` 高于上次基线，则保持原可提取 LP 的基线价值，并把池增长部分记为费用 LP；没有增长时不重分类。

已知 Pair 可能在下一次 `mint`/`burn` 时给 DEX 协议费接收方铸造 LP。设当前 Pair LP 供应为 `S`、`rootK = sqrt(reserveToken * reserveParent)`、`rootKLast = sqrt(kLast)`。按配置费率约分得到协议费系数 `a = protocolFee / gcd`、LP 系数 `b = lpFee / gcd`。协议费关闭、`kLast == 0` 或 `rootK <= rootKLast` 时，待铸协议费 LP 为零；否则：

```text
pendingProtocolFeeLp = floor(S * (rootK - rootKLast) * a / (b * rootK + a * rootKLast))
effectiveSupply = S + pendingProtocolFeeLp
```

该预测必须与目标 DEX 实际协议费公式及配置一致，避免 LP 供应分母漏算协议费：

```text
sqrtKOfLp = floor(sqrt(reserveToken * reserveParent) * accountedLp / effectiveSupply)
withdrawableLpNew = floor(withdrawableLpOld * sqrtKOfLpOld / sqrtKOfLp)
feeLpNew = accountedLp - withdrawableLpNew
```

`accountedLp = withdrawableLp + feeLp`。Pair 储备增长来源不限于交易费；捐赠后同步进入储备的增长也会依同一规则计入费用份额。目标 AMM、`feeTo`/`kLast` 语义及费率参数须与实际部署一致，兼容性要求见 [Compatibility 规格](https://github.com/LOVE20BSC/compatibility/blob/main/SPEC.md)。

任何地址可调用 `settleFees`。每个社区每轮至多实际结算一次，结算量为：

```text
settlementUnit = floor(effectiveSupply * FEE_SETTLEMENT_RATIO / 1e18)
```

结算单位为正、费用 LP 足够、该轮未结算，且该 LP 按两侧储备均可取得非零资产时，Stake 销毁一个结算单位的费用 LP。`FEE_SETTLEMENT_RATIO` 须大于零且不超过 `2.5e15`。取回的社区 Token 与父 Token 中，父 Token 经 Router 换成社区 Token；社区 Token 合计后销毁。

费用 LP 不足阈值或两侧产出不足时，费用留在账本内。Pair、Router 或 Token 操作失败时，`settleFees` 整笔回滚，包括本次重分类。未达到结算条件或结算失败均不占用当轮的成功次数，任何地址都可以在同一轮再次调用。

## 加速质押

加速质押是社区 Token 本金，不形成治理权；其有效份额进入 Vote 快照并参与加速激励分配。加速质押须已有流动性质押，并沿用已有承诺期。

单人加速质押上限按当前轮的社区流动性本金、代币供应和治理权占比计算：

```text
baseCap = floor(T * totalSupply / MAX_SUPPLY) * 2 * BOOST_STAKE_SUPPLY_FACTOR
memberCap = floor(baseCap * memberGovPower / totalGovPower) * BOOST_STAKE_MULTIPLIER
```

其中 `T` 是 Stake 账本记录的社区 Token 流动性本金，不使用 Pair 现货储备或 LP 市值；因而短时储备操纵不会改变上限。因真实入池本金及承诺期形成的治理权占比决定额度，此设计降低闪电贷等短时池状态操纵个人额度的风险。社区不另设聚合上限；各成员的个人上限分别校验。`totalGovPower == 0` 时个人上限为零。部署参数 `BOOST_STAKE_SUPPLY_FACTOR` 和 `BOOST_STAKE_MULTIPLIER` 均须大于零。

上限会随社区 Token 被销毁、流动性本金提取或治理权占比变化而下降。既有加速质押不会自动削减，但超过当前个人上限时，新的加速存入不得通过。仓位融合只迁移既有份额，不视为新增存入，因此允许融合后目标仓位超过个人上限。

## 解锁与提取

仅成员身份 NFT 的当前持有人可以申请解锁。本轮已在该社区推举提案或投票，也可以申请；申请成功时记录当前阶段，治理权和加速权立即归零，已推举的提案和已投出的票数保留。两类质押份额均保留至提取，期间不得增加、融合或放弃该仓位的质押。

申请者必须等待承诺轮数完整经过。若在 Phase `R` 申请、承诺期为 `P`，只有 `currentPhase > R + P` 才能提取；等于边界的 Phase 仍不能提取。提取须由当前 NFT 所有人发起，同一操作归还流动性和加速资产；NFT 转移不重置等待期。

提取的可提取 LP 按份额比例向下取整。若结果为零，成员仍可完成退出并取回加速代币，未分配的 LP 尾差保留给其余仓位。若 LP 数量非零且池两侧都能产出非零 Token，则烧毁 LP、返还两种 Token；若一侧按 Pair 取整会为零，则将 LP 原样转给成员，由成员自行退出 Pair，避免整笔退出永久失败。

提取先完成费用 LP 重分类，然后按成员份额取回资产。提取路径不执行费用 LP 销毁、父币兑换或社区 Token 销毁，也不为费用处理预留 Gas。费用 LP 留在账本内，由任何人通过 `settleFees` 在合适的时间主动结算。

成员 LP 赎回、实际到账校验、加速资产转出、Pair 快照或重分类自身失败时，整个提取回滚。

## 放弃质押

成员身份 NFT 的当前持有人可以分别放弃该身份在指定社区的加速质押和流动性质押。每次放弃该类质押的全部份额，无资产返还。仓位须尚未申请解锁。本轮已推举提案或投票的身份也可放弃。

| 操作 | 条件 | 对成员和社区的影响 |
| --- | --- | --- |
| 放弃加速质押 | 加速份额大于零 | 加速份额和加速权归零，社区加速总份额和总加速权等额扣减。Stake 销毁等量的社区代币。保留流动性质押、治理权、承诺解锁期和融合等待期起点 |
| 放弃流动性质押 | 流动性质押份额大于零，加速份额为零 | 清除仓位和融合等待期起点，治理权归零。社区扣除该身份的流动性质押份额和治理权，将对应的可提取 LP 转为费用 LP |

从当轮起，Stake 将扣减的加速权计入社区的 `totalBoostPowerRemoved`，将扣减的治理权计入 `totalGovPowerRemoved`。此前轮次的记录、本轮已推举的提案、已投票数和 [Vote 记录的加速权快照](06-vote.md#加速质押快照)均保留。

放弃加速质押时，销毁的社区代币立即计入 `totalBurnedToken`。放弃流动性质押转入的费用 LP 按实际结算进度计入累计值。每次结算时，取回并用于兑换的父代币计入 `totalParentTokenBurned`，直接取回和兑换所得的社区代币合计销毁后计入 `totalBurnedToken`。

放弃流动性质押时，Stake 先按[池增值与手续费](#池增值与手续费)的规则重分类，不在该操作中执行费用销毁，再按扣减前的社区流动性质押总份额分别计算以下两项。

```text
转入费用的 LP = floor(重分类后的可提取 LP 总量 × 放弃份额 / 社区总份额)
扣减的流动性本金 = floor(社区流动性本金 × 放弃份额 / 社区总份额)
```

可提取 LP 与费用 LP 等量划转，LP 总量和重分类基线不因划转而改变。转入量取整为零时仍可放弃，尾差留在可提取 LP 中。新转入的费用 LP 在后续满足条件时按同一规则结算。

### 放弃记录

Stake 按社区分别追加两类放弃记录。每笔记录包含治理轮、区块号、成员身份、发起人和放弃的份额。流动性质押记录还包含转入费用的 LP 数量。

两类记录均支持按社区或社区内的成员身份分页查询，默认按追加顺序返回，`reverse = true` 时倒序返回。起点越界或 `limit = 0` 时返回空列表，仍返回符合条件的记录总数。

## 质押融合

融合将同一社区、同一 Token 下的来源身份仓位整体迁至目标身份，可作为承诺期内转让治理仓位的路径。来源 NFT 所有人发起；目标 NFT 可由其他人持有，但必须存在。

- 来源和目标须不同，双方均不得处于解锁中；来源必须有流动性质押，且来源身份本轮未推举或投票。
- 最近一次“大额质押”的轮次作为融合等待期起点：仅新增的流动性质押份额或加速份额严格大于成员原有同类份额时更新该轮次；目标接收融合时，若转入的同类份额严格大于目标原有份额，也更新目标起点。单独延长承诺期不重置起点。当前轮须严格大于来源起点加来源承诺期后才可融合。
- 空目标继承来源承诺期；非空目标承诺期不得短于来源，已有期限保持不变。
- 来源的全部流动性份额和加速份额移入目标。来源治理权归零，目标按融合后份额和目标承诺期重算治理权；社区总治理权按差额更新。成员及社区的历史记录不回写。
- 目标本轮已投票不阻止接收质押；融合增加的治理权可按 Vote 规则继续用于该轮投票。来源本轮已推举或投票则禁止转出。

## 接口与历史查询

质押、查询、事件和错误 ABI 见 [`IStake.sol`](../../src/interfaces/IStake.sol)。治理历史库 `StakeRoundHistory` 提供成员与社区的按轮时点值。`StakeLiquidity` 内部库复用 LP 赎回、精确到账校验和兑换销毁逻辑，编译进 Stake，部署时无需链接库地址。费用 LP 重分类仍保留在 Stake 内，因为它直接维护 Stake 的账本基线并发出重分类事件。
