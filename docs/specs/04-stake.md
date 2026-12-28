# Stake

Stake 只接受 Launch 登记的社区代币，按社区和 `memberId` 记录质押份额、治理权和解锁状态。社区代币与父币交易对（Pair）的流动性凭证（LP）由 Stake 持有，成员份额只记入账本。

## 流动性质押与治理权

任何人都可自费为已有身份增加质押。首次质押由出资人在部署范围内选择承诺解锁期，`0 < PROMISED_WAITING_PHASES_MIN <= PROMISED_WAITING_PHASES_MAX`。已有期限只能由身份 NFT 当前持有人延长，禁止缩短。

`stakeLiquidity` 的两侧期望量须为正。任一储备为零时按期望量入池，否则按储备比例计算。

```text
parentOptimal = floor(tokenDesired * reserveParent / reserveToken)
tokenOptimal = floor(parentDesired * reserveToken / reserveParent)
```

若 `parentOptimal <= parentDesired`，转入 `(tokenDesired, parentOptimal)`，否则转入 `(tokenOptimal, parentDesired)`。只扣实际入池量，到账须精确，铸出的 LP 须大于零。

入池前先重分类，取可提取 LP 余额 `withdrawableLpBefore`。新增份额和未申请解锁的成员治理权按下式计算。

```text
sharesAdded = totalShares == 0 or withdrawableLpBefore == 0
    ? lpMinted
    : floor(totalShares * lpMinted / withdrawableLpBefore)

govPower = liquidityShares * promisedWaitingPhases
```

## 池增值与手续费

**重分类只调整账本。** 增加流动性质押、提取、放弃流动性质押和调用 `settleFees` 时，Stake 先按池状态划分可提取 LP 和费用 LP。查询只预览结果。直接转入 Stake 的 LP 不计入账本，捐赠给 Pair 并同步进储备的增值参与重分类。

### 有效供应与重分类

设 `S` 为 Pair 的 LP 总供应，`rootK` 和 `rootKLast` 分别为两侧储备乘积和 `kLast` 的整数平方根。协议费率与 LP 费率之比约分为 `a/b`。费率和 `feeTo`、`kLast` 的含义须与目标 DEX 一致。[DEX 兼容要求](https://github.com/LOVE20BSC/compatibility/blob/main/SPEC.md)

协议费关闭、`kLast == 0` 或 `rootK <= rootKLast` 时待铸协议费 LP 为零，否则按第一式预测下次铸造或赎回时的增发量。

```text
pendingProtocolFeeLp = floor(S * (rootK - rootKLast) * a / (b * rootK + a * rootKLast))
effectiveSupply = S + pendingProtocolFeeLp
accountedLp = withdrawableLp + feeLp
sqrtKOfLp = floor(rootK * accountedLp / effectiveSupply)
```

有效供应为零时 `sqrtKOfLp = 0`。仅当账内有 LP 且 `sqrtKOfLp > sqrtKOfLpOld > 0` 时，将增长部分划入费用 LP 并更新基线。

```text
withdrawableLpNew = floor(withdrawableLpOld * sqrtKOfLpOld / sqrtKOfLp)
feeLpNew = accountedLp - withdrawableLpNew
```

账内 LP 增减后，按操作后的池状态和账内 LP 总量重算基线。

### 独立结算

**只有 `settleFees` 执行费用结算。** 任何地址均可调用，每社区每轮最多成功一次，每次处理一个结算单位。部署范围为 `0 < FEE_SETTLEMENT_RATIO <= 2.5e15`。

```text
settlementUnit = floor(effectiveSupply * FEE_SETTLEMENT_RATIO / 1e18)
```

结算单位须为正，费用 LP 须够一个单位，按两侧储备计算的赎回量均须非零。满足条件时，Stake 赎回费用 LP，通过 Router 将父币换成社区代币，与直接赎回的社区代币一并销毁。兑换的父币和销毁的社区代币分别计入 `totalParentTokenBurned` 和 `totalBurnedToken`。

条件未满足时保留重分类结果。Pair、Router 或代币操作失败时，整笔结算连同重分类一起回滚。两种情况均不占用成功次数，可在同轮重试。

## 加速质押

已有流动性质押的成员可追加社区代币作为加速质押。加速份额计入[投票时的加速权快照](06-vote.md#加速质押快照)，不增加治理权。

```text
baseCap = floor(T * totalSupply / MAX_SUPPLY) * 2 * BOOST_STAKE_SUPPLY_FACTOR
memberCap = floor(baseCap * memberGovPower / totalGovPower) * BOOST_STAKE_MULTIPLIER
```

`T` 取账内社区代币流动性本金，独立于 Pair 现货储备。两个部署系数均须大于零。社区总治理权为零时个人上限为零。

上限按成员单独校验，社区无合计上限。新增存入后的加速份额须在当轮个人上限内。代币销毁、本金提取或治理权占比变化可使上限下降，已有份额仍保留。融合只迁移份额，允许接收后超限。

## 解锁与提取

仅身份 NFT 当前持有人可申请解锁和提取。即使本轮已推举或投票，也可申请解锁或放弃质押。两种操作都保留历史记录、当轮推举、已投票数和加速权快照。

申请解锁后，治理权和加速权立即归零，两类份额保留至提取。等待期间禁止增押、融合或放弃。转让 NFT 后等待期继续计算。

在阶段 `R` 申请、承诺期为 `P` 时，须到 `currentPhase > R + P` 才能一次取回两类资产。提取和放弃流动性质押都按重分类后的余额及扣减前的总份额计算。

```text
成员 LP = floor(可提取 LP 总量 × 成员流动性份额 / 社区流动性总份额)
扣减本金 = floor(社区流动性本金 × 成员流动性份额 / 社区流动性总份额)
```

| 提取时的成员 LP | 返还方式 |
| --- | --- |
| 取整为零 | 仍可退出，尾差留给其余仓位 |
| 大于零，两侧均有非零产出 | 赎回 LP，返还社区代币和父币 |
| 大于零，任一侧产出取整为零 | 直接返还 LP |

三种情况均原数返还加速资产。提取无需为结算预留 Gas。池快照、重分类、成员 LP 赎回、到账校验或转账失败，整笔提取回滚。

## 放弃质押

身份 NFT 当前持有人可在申请解锁前放弃某一类质押的全部份额，放弃后无法取回。

| 操作 | 条件 | 结果 |
| --- | --- | --- |
| 放弃加速质押 | 加速份额大于零 | 清零加速份额和加速权，销毁等量社区代币并计入 `totalBurnedToken`。保留流动性仓位、治理权、承诺期和融合等待期起点 |
| 放弃流动性质押 | 流动性份额大于零，加速份额为零 | 清除仓位和融合等待期起点，治理权归零。按[提取公式](#解锁与提取)扣减本金，将成员 LP 等量转入费用 LP |

社区同步扣减相应份额，移除的加速权和治理权分别累计至 `totalBoostPowerRemoved` 和 `totalGovPowerRemoved`。LP 划转保持账内总量和重分类后的基线。转入量取整为零也可放弃，尾差留在可提取 LP 中。转入的费用按实际结算进度计入销毁量。

### 放弃记录

两类记录按社区分别追加，包含治理轮、区块号、成员身份、发起人和放弃份额。流动性记录另含转入费用的 LP 数量。可按社区或社区内身份分页，默认按追加顺序，`reverse = true` 时倒序。起点越界或 `limit = 0` 时返回空列表和记录总数。

## 质押融合

来源身份的 NFT 持有人可将两类质押整体转入同社区的另一已有身份，目标可属于他人。双方都须未申请解锁。

- 来源须有流动性质押，本轮尚未推举或投票，且当前轮严格大于来源最近大额质押轮加承诺期。
- 新增或接收的任一类份额严格大于该身份原有同类份额时，将当轮记为最近大额质押轮。单独延长承诺期不重置起点。
- 空仓目标继承来源承诺期。有仓位的目标沿用自身承诺期，且须至少与来源一样长。
- 来源治理权归零，目标按合并后份额和承诺期重算，社区总治理权按差额更新。目标本轮已投票也可接收，并可继续使用新增治理权投票。

## 接口与历史查询

`StakeRoundHistory` 按社区、成员和轮次记录治理权与加速权。变动当轮生效，历史值保留，无变动轮次沿用最近记录，查询未来轮次回滚。`StakeLiquidity` 负责 LP 赎回、到账校验和兑换销毁，作为内部库编入 Stake。重分类与账本由 Stake 维护。[IStake.sol](../../src/interfaces/IStake.sol)
