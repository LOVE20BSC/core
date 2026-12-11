# Burn 历史事件档案

BNB Smart Chain（chain ID `56`）上的 Core 创世空投使用 Thinkium Burn 活动最终确定的份额。快照沿用相同的参与地址，将份额归一化为总量 `1e18`，并为每条记录保存 Merkle 证明。Core 将快照的 Merkle Root 配置到 `AirdropDistributor`，用于验证空投铸造。 [airdrop.json](../airdrop.json) · [core.params](../core.params)

本档案保存原始记录，以便 Thinkium RPC 无法访问时，社区复核者仍可独立重算各地址份额和 Merkle Root。

这些记录覆盖 Thinkium 主网（chain ID `70001`）上的 Burn 合约 `0xAf1165EC6C9E78b60B86FFbEB942F67f82Ce44d3`，区块范围从部署区块 `76042306` 到快照区块 `79145288`，两端均包含在内。快照区块哈希为 `0x70fc3f94f8aa150b7cd1b85c0f69f2ea1431ea0adc0b7a8cb35e47243adb7e0f`。

- `all-burn-logs.json.gz` 包含从 `eth_getLogs` 获取的 24,595 条日志对象，以 gzip 压缩的 UTF-8 JSON 数组保存。请求发送到 `https://proxy1.thinkiumrpc.net`，按 Burn 地址分段请求，每段连续覆盖最多 4,096 个区块，未设置 topic 筛选条件。RPC 返回的每条日志 `blockHash` 都是 `null`。该 gzip 文件的 SHA-256 为 `7f98dc750a5cc72453ee28ba21501248190855ed81e33fdbfca237d824bc56bf`。
- `deployment.json` 保存对同一 RPC 查询创建交易 `0xa90762614c3b96f03a42c9d032fc60d18db38b36b78bfe02c3e0f60e6cb849f3` 所得的 `eth_getTransactionByHash` 和 `eth_getTransactionReceipt` 响应。完整交易输入包含构造函数参数，包括类别权重和轮次配置。

部署版本中的 Burn 源码定义了计分规则和事件布局。 [Burn.sol](https://github.com/LOVE20TKM/burn/blob/10185d56b2cabd5276e58dea27c5ea272b07a1c2/src/Burn.sol) · [IBurn.sol](https://github.com/LOVE20TKM/burn/blob/10185d56b2cabd5276e58dea27c5ea272b07a1c2/src/interface/IBurn.sol)

创世快照遵循提交 `b26fd9c` 中的生成规则。Merkle 叶子按 `Burn.participants()` 的顺序排列，只包含份额大于零的账户。份额缩放并向下取整后，生成器将剩余量加到原始份额最大的账户。如果多个账户的原始份额并列最大，则按参与顺序将剩余量分给其中最先出现的账户。 [GenerateAirdropSnapshot.s.sol](https://github.com/LOVE20TKM/burn/blob/b26fd9c6d0a5554feca50274c642b1516d9e02a5/script/GenerateAirdropSnapshot.s.sol)
