# MemberNFT

MemberNFT 是 Core 通用、可转移的成员身份。协议记录以 `memberId` 关联，不以钱包地址作为成员历史的主键；各模块在需要成员授权时读取当前 NFT 所有人。身份转移不改写质押、治理、提案或投票历史。

## 身份与名称

成员可为自己创建身份。身份 ID 从 1 开始单调递增，不因销毁或转移而复用。每个身份保存创建时的原始名称供展示；名称查询使用规范化键。

名称按 UTF-8 字节计长，长度必须大于零且不超过部署参数 `MAX_NAME_LENGTH`。允许 ASCII 可打印字符（空格除外）及合法 UTF-8 字符。除 ASCII 空格、C0 控制字符和 DEL 外，以下码点也拒绝：C1 控制字符 U+0080–U+009F、U+00A0、U+00AD、U+034F、U+061C、U+115F–U+1160、U+1680、U+180E、U+2000–U+200F、U+2028–U+202F、U+205F–U+2064、U+2066–U+206F、U+2800、U+3000、U+3164、U+FEFF、U+FFA0。名称检查还拒绝非法 UTF-8、过长编码、UTF-16 代理码点及大于 U+10FFFF 的码点。

唯一性规范化只将 ASCII `A`–`Z` 转为 `a`–`z`，其余 UTF-8 字节保持不变；不执行 Unicode casefold、NFC 或 NFKC。故 ASCII 大小写变体视为同名，Unicode 规范等价但字节不同的名称不自动合并。

名称合法性与错误 ABI 见 [`IMemberNFT.sol`](../../src/interfaces/IMemberNFT.sol)。允许字符的精确码点范围及 UTF-8 边界是名称规则的一部分，实现时须覆盖合法与拒绝边界。

## 创建费用

创建身份时，费用由创建者以首币支付并立即销毁。设首币最大供应为 `MAX_SUPPLY`，当前供应为 `totalSupply`，输入名称字节长度为 `byteLength`：

```text
unmintedSupply = MAX_SUPPLY - totalSupply
baseCost = floor(unmintedSupply / BASE_DIVISOR)
mintCost = byteLength >= BYTES_THRESHOLD
    ? baseCost
    : baseCost * MULTIPLIER ^ (BYTES_THRESHOLD - byteLength)
```

费用参数及首币地址由构造函数固定，网络取值见部署配置。费用随首币当前未发行供应变化；名称越短（低于阈值）费用按倍率增加。费用转入或销毁失败时身份创建整体回滚。

`calculateMintCost` 只按输入字节长度报价，不检查名称合法性或唯一性。名称、身份、持有人和费用查询 ABI 见 [`IMemberNFT.sol`](../../src/interfaces/IMemberNFT.sol)。

## ERC-721 行为

身份遵循 ERC-721 转移语义，并实现 ERC-721 Enumerable。NFT 被销毁时，既有业务历史仍以其 `memberId` 记录；新身份不会复用该编号。`holders` 返回当前至少持有一个 MemberNFT 的唯一地址分页列表，其顺序不是稳定身份标识。标准转移、批准、元数据和枚举 ABI 以 OpenZeppelin ERC-721 标准及 [`IMemberNFT.sol`](../../src/interfaces/IMemberNFT.sol) 为准。

成功创建发出 `MemberMinted`，记录身份编号、持有人、原始名称、规范化名称、本次费用和销毁后的累计费用。事件 ABI 以接口定义为准。
