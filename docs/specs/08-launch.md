# Launch 与 LOVE20Token

Launch 创建并登记 Core Token，维护按社区 Token 隔离的子币发射次数。LOVE20Token 是单个社区的代币实例，创建时固定父币、供应上限、Mint 合约和首批供应接收方。

## 首币与 Token 关系

Launch 构造时创建唯一首币。首币父币是部署配置的根父币，首币不消耗成员发射次数。首币及后续子币各自拥有固定、不可更改的父币关系；普通子币只能以已登记 LOVE20 Token 为父币。

Launch 登记创建的 Token、父币、符号和首批供应接收方，并保留 Token → Distributor 的只读查询。Token 符号在 Launch 登记范围内唯一。Launch 在每个 Token 创建时创建或复用 Token/父币交易对；Stake 使用该交易对但不负责创建。

## 发射次数

发射次数由 Mint 按治理激励铸造规则产生，按父币社区和成员身份分别记账。每个父币社区有独立的累计发射次数上限；消耗和成员间融合不减少已产生次数。

- `addLaunchCount` 仅 Mint 可调用，正数增加指定社区成员的可用次数，并检查该社区累计次数不超过上限。
- 成员身份当前所有者可把指定数量的可用次数从自己的身份融合到另一已存在身份。源、目标必须不同；该操作只移动次数，不转移 Launch credit、质押或其他历史。
- 发射者选择某父币社区并使用该父币维度的一个可用次数创建子币。该子币父币由此次选择确定，之后不可修改。

治理激励铸造累积的 Launch credit 转换门槛按本次治理激励铸造前的供应计算：

```text
threshold = ceil((MAX_SUPPLY - totalSupplyBeforeMint) * LAUNCH_COUNT_THRESHOLD_RATIO / 1e18)
newCount = min(floor(launchCreditAfterMint / threshold), MAX_LAUNCH_COUNT - issuedLaunchCount)
```

每笔治理激励铸造均重新按当时供应计算门槛，因此领取顺序会影响剩余 Launch credit，也可能改变可得发射次数。提案激励铸造和代币销毁也会影响后续门槛。临近社区发射次数上限时，可新增次数按实际交易执行顺序分配。当前实现和此处公式保留这一规则，社区可以自行选择领取时机，协议不对不同领取顺序进行补偿或拉平。

按铸造前供应量算出的门槛为零时，本次不累积发射额度，也不增加发射次数。达到社区发射次数上限后，停止累积新额度，保留已有的未转换额度。

## 子币发射

发射者必须是次数所属 MemberNFT 身份的当前所有者，且在所选父币社区至少有一次可用发射次数。父币须已登记；Distributor 非零；子币符号须符合配置的长度和字符规则且全局唯一。创建时从该父币符号生成子币名称，子币 Token 的父币关系与本次消耗次数所属社区相同。

一次发射在同一交易内完成：扣减次数、创建 LOVE20Token、登记 Token 与父币等查询关系、创建或复用 Pair，并按分发模式执行可选 Callback。任一步失败，次数扣减、新 Token、登记和 Pair 操作整体回滚。

`NoCallback` 不调用 Distributor。`Callback` 要求 Distributor 为合约，Launch 在发射状态写入完成后调用 `onTokenLaunched` 并透传 `distributorData`。回调失败会使整笔发射回滚。具体回调 ABI 见 [`ILaunchDistributor.sol`](../../src/interfaces/distributor/ILaunchDistributor.sol)。

当前实现可在测试网络为以 `Test` 开头父币符号的子币添加 `Test` 前缀以避免混淆。这是环境命名约定，不属于发射权、分配或治理规则。

## LOVE20Token 供应

Token 创建时将 `LAUNCH_AMOUNT` 初始供应铸给 Distributor；`0 < LAUNCH_AMOUNT <= MAX_SUPPLY`。之后只有固定的 Mint 合约可调用 Token `mint`，且新铸造后当前供应不得超过 `MAX_SUPPLY`。任何持币者可销毁自己的代币，销毁会降低当前供应并重新留出可铸空间；上限约束当前供应，不限制累计历史铸造量。父币地址、Mint 地址和供应上限在 Token 构造时固定。

## 查询与接口

Launch 可查询首币、任意登记 Token 的父币与 Distributor 关系、Token 是否登记、各成员剩余发射次数、社区累计已产生次数，及按集合分页的 Token、子币列表和按 Distributor 分组的 Token 列表。未登记 Token 的单值查询返回零地址。查询次序、分页参数、事件和错误 ABI 见 [`ILaunch.sol`](../../src/interfaces/ILaunch.sol)；Token 标准接口与专属供应行为见 [`ILOVE20Token.sol`](../../src/interfaces/ILOVE20Token.sol)。
