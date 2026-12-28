# Launch 与 LOVE20Token

## 首币与 Token 关系

Launch 部署时创建唯一首币，使用配置的根父币，免扣发射次数。此后子币只能选择已登记的社区代币为父币。每个代币的父币关系在创建时固定。

Launch 先登记代币、父币、唯一符号和首批供应接收方（Distributor），再创建或复用该代币与父币的交易对，供 [Stake](04-stake.md) 使用。

## 发射次数

发射额度和可用次数按父币社区、成员身份分别记账。只有 Mint 可调用 `addLaunchCount`，新增次数须大于零。每社区累计发放的次数受 `MAX_LAUNCH_COUNT` 限制，消耗或融合均不释放名额。

每次铸造[治理激励](07-mint.md#治理激励)时，Mint 用铸造前的供应量计算门槛。门槛为零或累计次数已达上限时，保留原有额度，跳过本次累积与换算。其余情况按下式计算。

```text
threshold = ceil((MAX_SUPPLY - totalSupplyBeforeMint) * LAUNCH_COUNT_THRESHOLD_RATIO / 1e18)
launchCreditAfterMint = launchCreditBeforeMint + mintedAmount
newCount = min(floor(launchCreditAfterMint / threshold), MAX_LAUNCH_COUNT - issuedLaunchCount)
remainingCredit = launchCreditAfterMint - newCount * threshold
```

**按交易执行顺序分配剩余次数。** 成员自行选择铸造时机。铸造治理激励、铸造提案激励或销毁代币都可能改变后续门槛，进而影响剩余额度和可得次数。

身份 NFT 持有人可将可用次数部分或全部融合到同社区另一已有身份，转入次数须大于零。发射额度、质押和历史记录仍归原身份。

## 子币发射

身份 NFT 当前持有人每发射一个子币，消耗所选父币社区的一次可用次数。子币符号须满足配置的长度和字符要求。父币符号以 `Test` 开头时，子币符号也加上 `Test` 前缀。最终符号须全局唯一，名称为 `子币符号@父币符号`。

Distributor 地址须非零。`NoCallback` 跳过回调。`Callback` 要求 Distributor 为合约，建池或复用交易对后调用 `onTokenLaunched` 并透传 `distributorData`。扣次、创建、登记、建池和回调任一步失败，整笔发射回滚。[回调接口](../../src/interfaces/distributor/ILaunchDistributor.sol)

## LOVE20Token 供应

创建时向 Distributor 铸造 `LAUNCH_AMOUNT`，满足 `0 < LAUNCH_AMOUNT <= MAX_SUPPLY`。此后仅构造时绑定的 Mint 可增发。任何持币人可销毁自有代币，等量恢复可铸额度。`MAX_SUPPLY` 固定，限制当前供应量。[ILOVE20Token.sol](../../src/interfaces/ILOVE20Token.sol)

## 查询与接口

Launch 提供首币、登记状态、符号对应地址、父币、Distributor、成员剩余次数和社区累计次数查询。地址查询未命中时返回零地址。全部代币、指定父币的子币及同一 Distributor 的代币均可按创建顺序分页。[ILaunch.sol](../../src/interfaces/ILaunch.sol)
