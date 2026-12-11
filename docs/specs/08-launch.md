# Launch

Launch 负责首币部署、LOVE20Token 创建、基础发射与次数账本。

## 部署与首个代币

首币参数、依赖和供应量配置在 `Launch` 的构造函数 `constructor(LaunchInitParams)` 中一次性传入并固定：

由构造函数固定的 Launch 配置状态变量使用大写 `public` 命名并直接提供同名 getter：`LAUNCH_COUNT_THRESHOLD_RATIO`、`MAX_LAUNCH_COUNT`、`TOKEN_SYMBOL_LENGTH`、`LAUNCH_AMOUNT` 和 `MAX_SUPPLY`。

完整 ABI 见 [`ILaunch.sol`](../../src/interfaces/ILaunch.sol)。

部署顺序固定为 `Phase → AirdropDistributor → Launch → MemberNFT → Stake → Submit → Vote → Mint`：

1. `Phase` 以构造参数部署。
2. `AirdropDistributor` 接收脚本预测的 `Launch` 和首币地址。构造函数读取已经部署的 `Phase`，按配置的延迟确定首币开放轮次，并一次写入首币的分发配置。详见 [AirdropDistributor](10-airdrop-distributor.md)。
3. `Launch` 以 `LaunchInitParams` 部署；构造函数内写入依赖（含 Pair Factory）、发射参数和供应量配置，按固定顺序创建首币 → 登记首币（`FIRST_TOKEN_ADDRESS` 与五个登记账本）→ **创建或复用首币的 Pair** → 发出 `GenesisTokenCreated`。构造函数内只允许这一次 CREATE，因此首币地址按 `computeCreateAddress(launchAddress, 1)` 预测；`Launch` 的 `distributor` 就是这个 `AirdropDistributor`，部署后核对首币地址与预测值一致。
4. `MemberNFT` 以构造参数部署，首币地址取自 `Launch.FIRST_TOKEN_ADDRESS()`（真实地址，不使用 `tokens(0)` 查询）；`MemberNFT` 不保存 Launch 地址。
5. `Stake`、`Submit`、`Vote`、`Mint` 依次构造。脚本在部署 `Vote` 前按部署者 nonce 预测它的地址，在部署后立即核对 `Stake.VOTE_ADDRESS()`。`MemberNFT` 和 `Mint` 的地址同样在部署前预测、部署后核对。

`Launch` 构造函数不保存或校验部署者地址；成功部署即完成配置，无需后续初始化交易。构造函数执行完毕后，`Launch` 的查询入口才可供外部调用。部署是否成功由发布前检查脚本判定——逐项核对依赖地址、首币名称与符号、首币分发地址、发射参数、供应量配置和首币登记结果，任何不一致即重新部署。

首币不消耗成员发射次数，不带分发数据，固定采用 `NoCallback`。构造函数任一步失败即部署回滚；成功后不得替换依赖或改写首币；构造函数把首币地址记录为 `FIRST_TOKEN_ADDRESS` 并通过同名 getter 公开，首币身份只由该地址判定，不再由「父币是根父币」推断。**Launch 拥有 Pair 生命周期**：每创建一个代币（首币与子币相同），都在同一笔交易内查询 `PAIR_FACTORY_ADDRESS.getPair(tokenAddress, parentTokenAddress)`；不存在时调用 `createPair`，已存在时复用该 Pair，因此预先存在的正确 Pair 不会阻断发射；`Stake` 只在首次质押时读取并保存该地址，不创建 Pair。Launch 不重复铸造首批供应。部署参数的含义见 [参数表](00-protocol-model.md#部署参数)。

`Launch` 构造函数的校验与回滚：

| 条件 | 回滚错误 |
| --- | --- |
| 首币名称或符号为空 | `TokenNameEmpty()` / `TokenSymbolEmpty()`，由首币创建路径校验 |
| 首币建池时工厂返回零地址 | `PairCreationFailed(ROOT_PARENT_TOKEN_ADDRESS)`；正常 UniswapV2 工厂返回 pair 或回滚，该错误保留给“返回零地址”的 V2 兼容工厂 |
| 首币创建时代币构造函数拒绝 | `ZeroInitialSupply()` / `MaxSupplyBelowInitialSupply(initialSupply, maxSupply)` / `ZeroDistributorAddress()`（透传） |

`0 < launchCountThresholdRatio <= 1e18`、`maxLaunchCount > 0`、`tokenSymbolLength > 0`、`0 < launchAmount <= maxSupply`、首币 `distributor != 0` 由 DeployCore 广播前校验；依赖地址有代码与首币登记结果由 DeployCore 部署后校验；两者均由 21_check 独立复核；构造函数只保存配置，不做静态零值校验。首币创建仍经过 LOVE20Token 构造函数，零供应、最大铸币上限和零 distributor 由该构造函数独立拒绝（权限开放发射路径不能依赖部署脚本）。

首币符号不套用 `TOKEN_SYMBOL_LENGTH` 校验。首币名称和符号由构造参数给定，也不附加测试网 `Test` 前缀。

标准部署使用 [`AirdropDistributor`](10-airdrop-distributor.md) 接收首币供应。先部署分发合约，传入预测的首币地址、Merkle Root、领取延迟和非空快照 URI。随后 `Launch` 创建首币，直接将首批供应铸给分发合约。部署记录公开来源链、来源区块、Merkle Root 与首币地址，供独立复算。[首币公平发射说明](https://github.com/LOVE20BSC/docs/blob/main/core/fair-launch.md)

### 透传来源

| 来源 | 可能出现的 selector | 说明 |
| --- | --- | --- |
| `LOVE20Token` 构造函数 | `ZeroInitialSupply()`、`MaxSupplyBelowInitialSupply(uint256,uint256)`、`ZeroDistributorAddress()` | 构造函数创建首币与 `launchToken` 创建子币都会经过；Launch 不重复声明 |
| `IMemberNFT.ownerOf` | `ERC721NonexistentToken(uint256)` | `onlyMemberOwner` 与 `mergeLaunchCount` 的目标存在性 |
| `ILaunchDistributor.onTokenLaunched` | 原样冒泡分发合约的错误 | `Callback` 模式调用发射者选定的分发合约，失败则整笔发射回滚 |

## 代币登记与查询

`isLOVE20Token(tokenAddress)` 是登记状态的唯一判定入口：构造函数登记首币，`launchToken` 登记新创建的子币。对首币与所有由 Launch 创建的子币返回 `true`；对其余任何地址（WETH、EOA、其它合约）返回 `false`，不校验也不回滚。登记只写一次，不提供删除或改写入口。根父币（Router.WETH() 读取）不在登记范围内：`isLOVE20Token(ROOT_PARENT_TOKEN_ADDRESS)` 始终为 `false`（见[根父币的用途](#根父币的用途)）。

登记状态记录为「代币地址 → 父币地址」，由 Launch 自己维护：非零即已登记，首币的父币地址是 `ROOT_PARENT_TOKEN_ADDRESS`。`parentToken(tokenAddress)` 是读取入口，`isLOVE20Token` 也用它判定，不读取代币合约的 `PARENT_TOKEN_ADDRESS()`：无关合约同样能实现这个 getter，而 EOA 与非合约地址调用它会回滚，与上面的返回约定冲突。

Launch 维护五个查询账本，都由上述两个入口写入：

| 账本 | 作用 |
| --- | --- |
| 创建顺序的已发射代币列表 | `tokens(offset, limit, reverse)` 分页读取；包含首币 |
| 代币地址到父币地址 | `parentToken(tokenAddress)` 单点读取；未登记地址返回零地址 |
| `parentTokenAddress` 到子币列表 | `childTokens(parentTokenAddress, offset, limit, reverse)` 分页读取；`childTokens(ROOT_PARENT_TOKEN_ADDRESS)` 只返回首币 |
| `distributor` 到已发射代币列表 | `tokensByDistributor(distributor, offset, limit, reverse)` 分页读取；按该地址接收首批供应的代币聚合，包含首币 |
| 符号到代币地址 | `tokenAddressBySymbol(symbol)` 单点读取；首币与子币都登记，因此子币符号全局唯一 |

`distributor` 是发射者显式指定的首批供应接收地址（可为 EOA 或合约），不是发射者身份、不是 `launcherMemberId`，也不等同于 `AirdropDistributor` 自己维护的配置列表。索引严格取构造函数或 `launchToken` 的 `distributor` 入参：首币取 `LaunchInitParams.distributor`，子币取发射参数；两种分发模式都计入。`tokensByDistributor` 与其余发射账本在同一批次写入，因此 `Callback` 模式回调与重入发射时读到的列表和 `tokens` 一致。零地址与从未作为 distributor 使用过的地址都是普通空键，返回空数组与 `0`。该聚合是链上索引的一处例外，理由见 [ADR](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/adr/2026-11-12-distributor-token-list-onchain.md)。

分页语义与 `Phase.observations` 一致：`offset` 大于或等于总数时返回空数组与真实 `totalCount`，不校验也不回滚；`limit` 大于剩余条数时按剩余条数返回；`limit = 0` 只返回真实总数、用于取基数，不另设计数入口；`reverse` 为 `true` 时按从新到旧返回。未登记过的父币地址、未知的 `distributor` 都返回空数组与 `0`。分页查询都不限制写入条数，链上不提供全量遍历，只按页读取。

`tokensByDistributor` 的账本从合约部署时的构造函数开始写入，不提供对历史发射记录的回填入口：协议没有合约升级通道，已部署实例不自动获得该视图，需重部署。

子币符号必须全局唯一：`launchToken` 用施加 `Test` 前缀后的最终符号查询 `tokenAddressBySymbol`，已存在则回滚 `TokenSymbolAlreadyExists(keccak256(bytes(finalSymbol)))`；首币符号在构造登记时不需要冲突校验。

## 发射次数账本

Launch 只保存“成员可用整数次数”和“代币累计已产生次数”；次数如何从治理激励产生见 [Mint 的发射额度](07-mint.md#发射额度的生成)。计数维度只有已登记的 LOVE20 代币：每个社区代币各自记账，互不影响。

| 账本 | 所属与作用域 |
| --- | --- |
| `remainingLaunchCount[tokenAddress][memberId]` | Launch 保存成员可用整数次数 |
| `issuedLaunchCount[tokenAddress]` | Launch 保存该代币累计已产生次数；消耗与融合都不减少 |
| `MAX_LAUNCH_COUNT` | 每个代币维度各自的上限 |

- `remainingLaunchCount` 与 `issuedLaunchCount` 对任意 `tokenAddress`、`memberId` 可查询；未登记的 token 返回 `0`，不校验也不回滚。
- `addLaunchCount` 只允许 Mint 调用，其他调用者回滚 `NotMintContract(msg.sender)`。校验顺序固定为鉴权 → 参数 → 存在性 → 账本：`count` 必须大于 `0`，否则回滚 `ZeroCount()`；`tokenAddress` 必须是已登记 LOVE20 代币，否则回滚 `TokenNotRegistered(tokenAddress)`；必须满足 `issuedLaunchCount + count <= MAX_LAUNCH_COUNT`，否则回滚 `LaunchCountLimitExceeded(tokenAddress, count, MAX_LAUNCH_COUNT - issuedLaunchCount)`（载荷为请求量与剩余额度；Mint 已按剩余额度截断，此处是兜底）。上限判断不得依赖加法结果：任何使累计次数超过上限的 `count`（含极端大值）都必须回滚 `LaunchCountLimitExceeded(...)`，不能以算术溢出回滚收场，错误载荷也不得计算 `issuedLaunchCount + count`。
- 每次成功的 `addLaunchCount` 产生一条 `LaunchCountAdded`。
- 只增加 `remainingLaunchCount` 与 `issuedLaunchCount`，与治理激励铸造整体回滚；次数被消耗或融合都不释放累计上限。
- `addLaunchCount`、`mergeLaunchCount` 和 `launchToken` 的失败由各自的权限、参数与存在性校验决定，不存在一次性初始化状态；部署成功的判定见 [通用规则](01-common-rules.md#部署与安全)。

## 根父币的用途

`ROOT_PARENT_TOKEN_ADDRESS`（Router.WETH() 读取）用于：

- 首币的父币地址：写入首币的分发地址、`parentToken(FIRST_TOKEN_ADDRESS)`、`childTokens(ROOT_PARENT_TOKEN_ADDRESS)` 的首个元素、首币 `PARENT_TOKEN_ADDRESS` 与 `GenesisTokenCreated.parentTokenAddress`，并作为首币建池的报价资产；
- 部署期配置项：由 `LaunchInitParams` 传入并在构造函数保存，不新增也不改名。

## 次数融合

源、目标必须不同且存在，`count > 0`，源次数足够。只校验调用者持有源 NFT，不要求持有目标。成功后原子扣减源次数、增加目标次数；不转移 `launchCredit`，不改变其他质押、投票、发射历史或事件，也不减少目标既有状态。此操作可用于 NFT 场外交易。融合只在已登记代币的维度内进行。

校验顺序固定为鉴权 → 参数 → 存在性 → 账本：先校验调用者持有源 MemberNFT，再校验参数（源与目标不同、`count > 0`），再校验存在性（`tokenAddress` 已登记、目标 `memberId` 存在；源存在性由鉴权覆盖），最后校验源可用次数。

| 条件 | 回滚错误 |
| --- | --- |
| `sourceMemberId == targetMemberId` | `SourceEqualsTarget(sourceMemberId)` |
| `count == 0` | `ZeroCount()` |
| `tokenAddress` 不是已登记 LOVE20 代币 | `TokenNotRegistered(tokenAddress)` |
| 源或目标 `memberId` 不存在（含 `0`） | MemberNFT 的标准错误（`ownerOf` 回滚） |
| 调用者不持有源 MemberNFT | `NotMemberOwner(sourceMemberId)` |
| 源可用次数小于 `count` | `InsufficientLaunchCount(sourceMemberId, required, available)`，实参为 `(sourceMemberId, count, sourceCount)` |

不存在的 `memberId` 由 MemberNFT 的标准错误经 `ownerOf` 回滚，Launch 不为其新增自有错误；`memberId` 不从 `0` 开始，`0` 永远无效。

## 普通发射

当前成员 NFT 持有人可发射社区子币，消耗父代币社区的一次 `remainingLaunchCount`。发射依次校验鉴权、参数、父币及可用次数，扣减一次后创建子币。首批供应由子币构造函数铸给分发方。Launch 随后登记子币，创建或复用 Pair，并在 `Callback` 模式下调用分发方。任一步失败，子币创建、登记和次数扣减一并回滚。

`Launch` 扣减发射次数并写完五个登记账本后，才向 Pair 工厂查询或创建 Pair。若 Pair 工厂在此期间调用 `Launch` 的查询入口，读到的是已更新的代币登记和剩余发射次数。

发射、次数和代币查询接口均见 [`ILaunch.sol`](../../src/interfaces/ILaunch.sol)。

调用者必须是 `memberId` 对应身份 NFT 的当前持有人，并在父代币社区拥有至少一次可用发射次数。名称使用 `最终子币符号 + "@" + 父币符号`。

`tokenSymbol` 按 UTF-8 字节校验：字节长度必须等于部署配置的 `TOKEN_SYMBOL_LENGTH`；首字符必须为 ASCII `A-Z` 或汉字；其余字符必须为 ASCII `A-Z`、`0-9` 或汉字。汉字限定为 CJK 统一表意文字基本区 `U+4E00`–`U+9FFF` 的三字节编码；中英数字可混排，纯汉字符号要求配置长度为 3 的倍数（如配置 6 对应两个汉字）。字节长度不等于配置值时回滚 `InvalidTokenSymbolLength(length, TOKEN_SYMBOL_LENGTH)`；长度正确但字符集不合法时，其余任何字节序列——其他多字节字符、不完整的 UTF-8、超出基本区的码点——都回滚 `InvalidTokenSymbolCharacters()`。

测试网前缀按配置长度校验 `tokenSymbol` 后，根据 `parentTokenAddress` 的符号判断：判定符号前 `TEST_PREFIX_BYTES`（4）个字节等于 `Test` 时，生成的子币符号会增加 `Test` 前缀。前缀施加在校验之后，因此测试网子币的**配置长度**可以小于实际符号长度；但最终符号仍受 `MAX_TOKEN_SYMBOL_LENGTH = 32` 约束，超出即回滚 `TokenSymbolTooLong(length, 32)`。测试网要求 `tokenSymbolLength + TEST_PREFIX_BYTES <= MAX_TOKEN_SYMBOL_LENGTH`，部署脚本在配置校验阶段校验该不等式，并在部署后断言两个常量与 `Launch` 一致。首币不施加该前缀。

普通发射的父币必须是已登记 LOVE20 代币，`distributor` 非零。分发支持 `NoCallback` 和 `Callback` 两种模式。`distributorData` 是一段 `bytes`，无附加数据时传 `0x`。分发合约定义编码，Launch 原样透传。

分发回调接口见 [`ILaunchDistributor.sol`](../../src/interfaces/distributor/ILaunchDistributor.sol)。

`NoCallback` 不调用回调，且忽略 `distributorData`（不校验是否为空）；`Callback` 要求 `distributor` 为合约并调用 `onTokenLaunched`，原样透传 `distributorData`，回调失败则整笔发射回滚。首币的 distributor 是本仓库的 `AirdropDistributor`，固定在构造函数内完成配置，因此首币仍采用 `NoCallback`——Launch 构造函数不调回调；只有普通发射才可选择 `Callback`，例如把子币首批供应交给一个 `AirdropDistributor` 实例时。

回调仅由 Launch 调用，发生于代币创建、首批供应到账、代币登记与次数扣减之后；`TokenLaunched.launcherMemberId` 取本次 `memberId`。distributor 校验调用方并防止同一 token 重复处理；Launch 不开放额外的补触发回调入口。两种模式均允许非零合约接收，EOA 仅允许 NoCallback。

回调可重入 `launchToken`：外层账本（次数递减、代币列表、父币映射、符号映射、子币列表、distributor 代币列表）在回调前已封账，重入等价于同一交易内连续发射两次，两次都消耗该成员在对应父币维度的剩余次数。distributor 若需拒绝重入应自行加锁，不能依赖 Launch。

distributor 自行实现空投铸造与查询逻辑；`ILaunchDistributor` 只规定 `onTokenLaunched`，协议不要求 distributor 提供任何空投铸造入口。本仓库的 [`AirdropDistributor`](10-airdrop-distributor.md) 提供了具体的空投铸造与查询 ABI，属于该模块自己的约定，不构成对所有 distributor 的协议要求：它还允许子币发射者在发射后登记快照 URI（发现提示，不参与空投铸造判定），其 URI 鉴权从 `ILaunch.MEMBER_NFT_ADDRESS()` 派生 MemberNFT 地址并按 `ownerOf` 实时判定当前 `launcherMemberId` 持有人，不新增本合约构造参数或回调数据字段。发射者负责选择分发目标，承担其失败和 Gas 耗尽风险。

校验顺序固定为鉴权 → 参数 → 存在性 → 账本 → 扣减 → 最终符号唯一性：先校验调用者持有 `memberId`，再校验参数（`tokenSymbol`、`distributor` 与分发模式），再校验存在性（`parentTokenAddress` 为已登记 LOVE20 代币；`memberId` 存在性由鉴权覆盖），再校验账本余量并扣减次数，最后按施加 `Test` 前缀后的最终符号校验唯一性。唯一性校验必须排在父币存在性校验之后：最终符号要先读取已登记父币的符号才能得到。

`distributorData` 不参与校验：除了分发模式本身，Launch 不对它设任何条件，`NoCallback` 下直接忽略。

| 条件 | 回滚错误 |
| --- | --- |
| `tokenSymbol` 字节长度不等于 `TOKEN_SYMBOL_LENGTH` | `InvalidTokenSymbolLength(length, TOKEN_SYMBOL_LENGTH)` |
| `tokenSymbol` 字符集不合法 | `InvalidTokenSymbolCharacters()` |
| name 超过 `MAX_TOKEN_NAME_LENGTH` | `TokenNameTooLong(length, MAX_TOKEN_NAME_LENGTH)` |
| symbol 超过 `MAX_TOKEN_SYMBOL_LENGTH` | `TokenSymbolTooLong(length, MAX_TOKEN_SYMBOL_LENGTH)` |
| `distributor == address(0)` | `ZeroDistributorAddress()` |
| `Callback` 但 `distributor` 不是合约 | `DistributorNotContract(distributor)` |
| `parentTokenAddress` 不是已登记 LOVE20 代币（含零地址、EOA、根父币） | `ParentTokenNotRegistered(parentTokenAddress)` |
| `memberId` 不存在（含 `0`） | MemberNFT 的标准错误（`ownerOf` 回滚） |
| 调用者不持有 `memberId` | `NotMemberOwner(memberId)` |
| `remainingLaunchCount[parentTokenAddress][memberId] == 0` | `InsufficientLaunchCount(memberId, 1, 0)` |
| 施加 `Test` 前缀后的最终符号已登记 | `TokenSymbolAlreadyExists(keccak256(bytes(finalSymbol)))` |
| 建池时工厂返回零地址 | `PairCreationFailed(parentTokenAddress)`；正常 UniswapV2 工厂返回 pair 或回滚，该错误保留给“返回零地址”的 V2 兼容工厂 |

## 事件

事件契约如下；`GenesisTokenCreated` 的 `tokenAddress`、`parentTokenAddress` 带 `indexed`；`TokenLaunched` 的 `tokenAddress`、`parentTokenAddress`、`launcherMemberId` 带 `indexed`；其余字段用于链下重建。创世与普通发起拆成两个事件，`TokenLaunched` 不携带哨兵 `launcherMemberId = 0`。

| 事件 | 触发入口 | 字段取值 |
| --- | --- | --- |
| `GenesisTokenCreated(tokenAddress, parentTokenAddress, distributor, name, symbol)` | 构造函数创建首币 | `tokenAddress` 为首币地址；`parentTokenAddress` 为 `ROOT_PARENT_TOKEN_ADDRESS`；`distributor` 为首批供应接收者；`name` 和 `symbol` 为构造参数原值。无 launcher 字段。构造函数先登记 `FIRST_TOKEN_ADDRESS` 与五个登记账本，再通过 `_ensurePair` 创建或复用 Pair。本事件随后发出，是构造期的最后一条日志。`MemberNFT` 的首币绑定已移到它自己的构造函数，不产生日志也不回调 |
| `TokenLaunched(tokenAddress, parentTokenAddress, launcherMemberId, distributor, distributorMode, name, symbol)` | `launchToken` 每次成功发射 | `tokenAddress` 为新创建的代币地址；`parentTokenAddress` 为本次已登记的父币；`launcherMemberId` 为本次 `memberId`；`distributor` 为首批供应接收者；`distributorMode` 为本次分发模式；`name` 和 `symbol` 与最终部署的 LOVE20Token 完全一致（子币为加 `Test` 前缀后的最终值）。发出时机在代币创建、首批供应到账、代币登记与次数扣减之后，先于 distributor 回调 |
| `LaunchCountAdded(tokenAddress, memberId, count, issuedCount, memberRemaining)` | `addLaunchCount` | `tokenAddress` 为本次写入的已登记代币账本；`count` 为本次新增次数；`issuedCount` 为该代币累计已产生次数（后置值）；`memberRemaining` 为该成员在该代币账本的可用余额（后置值）。一次成功写入恰好一条 |
| `LaunchCountMerged(tokenAddress, sourceMemberId, targetMemberId, count, sourceRemaining, targetRemaining)` | `mergeLaunchCount` | `count` 为本次融合转移的次数；`sourceRemaining` / `targetRemaining` 为融合后源、目标成员的可用余额 |
| `LaunchCountConsumed(tokenAddress, memberId, remaining)` | `launchToken` 扣减次数后 | `remaining` 为扣减后该成员在该账本维度的可用余额；一次发射固定消耗一次，消耗量由事件名承载，不再单列恒为 `1` 的 `count`。发出时机早于 `TokenLaunched` 与 distributor 回调 |

次数消耗独立成事件：`LaunchCountConsumed` 记录 `launchToken` 的扣减事实（含后置余量），`TokenLaunched` 只记录发射结果；索引器按 `LaunchCountConsumed` 折叠余量，无需回查 `remainingLaunchCount`。

- 首币由构造函数发出 `GenesisTokenCreated`（无 launcher 字段）；普通发射由 `launchToken` 发出 `TokenLaunched`；构造函数、`launchToken`、`addLaunchCount`、`mergeLaunchCount` 之外的入口不产生上述事件。
- `GenesisTokenCreated` 与 `TokenLaunched` 同时记录创建所需的代币元数据；不再另发旧 `ILOVE20TokenFactory` 的 `TokenCreate`。
- 链上查询覆盖全部已发射代币、某社区的子币列表、按 `distributor` 聚合的代币列表和符号到地址（见 [代币登记与查询](#代币登记与查询)）；按成员聚合的发射历史仍由 `TokenLaunched` 的 `launcherMemberId` 链下索引，首币不进入该索引。按 distributor 聚合是链上索引的一处例外，见 [ADR](https://github.com/LOVE20BSC/matt-gov/blob/main/docs/adr/2026-11-12-distributor-token-list-onchain.md)。

## LOVE20Token 创建

`Launch` 直接保存 `LAUNCH_AMOUNT`、`MAX_SUPPLY`，并在内部创建 LOVE20Token。创建时把 `MINT_ADDRESS` 作为 `minter` 写入 LOVE20Token，把首批供应直接铸给 `distributor`，并在同一笔内向 `PAIR_FACTORY_ADDRESS` 为该代币建池；不创建 SL/ST。首币的父币为 `ROOT_PARENT_TOKEN_ADDRESS`，普通发射的父币必须是已登记 LOVE20 代币；发射次数和分发回调由 Launch 检查。

## 实现约束

Launch 的事件和错误定义见 [`ILaunch.sol`](../../src/interfaces/ILaunch.sol)；LOVE20Token 的公开 ABI 见 [`ILOVE20Token.sol`](../../src/interfaces/ILOVE20Token.sol)。

LOVE20Token 使用构造函数接收 `name`、`symbol`、`initialSupply`、`maxSupply`、`distributor`、`minter` 和 `parentTokenAddress`；构造函数不属于 Solidity `interface` ABI。其运行时函数、事件和错误以 [`ILOVE20Token.sol`](../../src/interfaces/ILOVE20Token.sol) 为准。

LOVE20Token 的错误走本地具体错误：零 `initialSupply` 回 `ZeroInitialSupply()`；`initialSupply` 大于 `MAX_SUPPLY` 回 `MaxSupplyBelowInitialSupply(initialSupply, maxSupply)`；零 `distributor` 回 `ZeroDistributorAddress()`；`minter`、`parentTokenAddress` 不在构造函数校验代码（部署后由绑定核对兜底）；`mint` 超出剩余供应回 `MaxSupplyExceeded(amount, remaining)`；非 `minter` 回 `NotMinter(msg.sender)`。标准 ERC20 错误由 `IERC20Errors` 继承进入 ABI，不重复声明。

- LOVE20Token 不提供 `init`；构造函数直接接收 `name`、`symbol`、`initialSupply`、`maxSupply`、`distributor`、`minter` 和 `parentTokenAddress`。
- `MemberNFT` 的首币地址在自身构造函数传入（取自 `Launch.FIRST_TOKEN_ADDRESS()`）；MemberNFT 不保存 Launch 地址，费用代币地址是唯一外部地址依赖。
- `MINT_ADDRESS` 在构造后不可变更，并作为此后每个 LOVE20Token 的 `MINTER`。升级 Mint 需要连同 `Launch` 一起重部署，已发射代币的 `minter` 不会随之改写。发布检查应同时核对 `Launch.MINT_ADDRESS` 与首币 `MINTER`：二者不一致说明部署引用了不同的 Mint，表现为「能加次数不能铸币」或反之。


验收见 [Core 验收](09-testing.md)。
