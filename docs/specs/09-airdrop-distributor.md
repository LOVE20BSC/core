# AirdropDistributor

AirdropDistributor 按地址与份额的 Merkle 快照分配 Token。首币由 Distributor 构造时配置；子币须由 Launch 以 Callback 模式发射并调用 Distributor 配置。每个 Token 的 Root、领取轮次、份额账本和领取状态相互独立。

Distributor 只验证领取者提交的证明，不在链上判断快照来源、完整名单或份额总和。完整快照必须公开，供任何人核对。

## 配置

配置包括非零 Merkle root 和绝对起始轮。同一 Token 只能配置一次。首币配置在构造时完成；子币配置仅允许 Launch 回调，回调数据为 `abi.encode(merkleRoot, claimableFromRound)`，且编码长度为 64 字节。

起始轮必须大于等于配置时的当前轮。若 Phase 尚未开始且 `currentPhase() == 0`，最低起始轮为 1。达到起始轮的当轮即可领取。起始轮配置后固定，不随 Phase 后续校准变更。

子币回调先检查调用方（`NotLaunchContract`），再检查数据长度（`InvalidDistributorDataLength`）。首币和子币配置依次拒绝重复配置（`TokenAlreadyConfigured`）、零根（`ZeroMerkleRoot`）和过早的起始轮（`ClaimableFromRoundTooEarly(claimableFromRound, minimumRound)`）。若交易执行时已超过指定轮次，配置失败。

`claimableFromRound(tokenAddress)` 返回该 Token 已配置的起始轮，与 `airdropInfo(tokenAddress).claimableFromRound` 一致。未配置时返回 0。

每个 Token 使用固定分母 `TOTAL_SHARE = 1e18`。快照发布方须保证所有叶子份额之和恰为该值，且每项份额为正。链上不遍历或校验完整叶子集合；总份额不足会留下无人能领取的余额，总份额超出则部分份额无法通过剩余额度检查。

## Merkle 资格与领取

叶子按以下规则生成，Merkle 节点使用排序后哈希：

```text
leaf = keccak256(bytes.concat(keccak256(abi.encode(claimer, share))))
```

调用 `claim(tokenAddress, share, proof)` 时，领取者固定为 `msg.sender`，不能指定其他收款人。每个地址对每个 Token 最多领取一次。领取须同时满足：Token 已配置、当前 Phase 已达到开放轮次、`share > 0`、`share` 不大于该 Token 剩余份额，且证明匹配 `(msg.sender, share)`。

有效领取金额按交易执行时 Distributor 的 Token 余额与剩余份额计算，向下取整：

```text
remainingShare = TOTAL_SHARE - totalClaimedShare
amount = floor(tokenBalance * share / remainingShare)
```

领取者一次领取其叶子对应的全部份额，不支持部分领取。领取次序可能影响整数取整尾差。对已配置 Token 向 Distributor 无偿转入同种代币，会增加剩余份额可分配的余额，不减少领取者的份额权。

标准部署要求初始供应量不少于 `TOTAL_SHARE` 的最小单位（`LAUNCH_AMOUNT >= 1e18`）。配合正份额条件，可保证有效领取金额至少为一个最小单位；合约不另设 `amount == 0` 拒绝分支。

`claimableAmount` 使用同一资格和金额规则作只读预估；失败返回零，成功返回查询时点金额。余额或剩余份额之后变化时，实际结果也会变化，预估值不是领取承诺。

## URI 与授权

快照 URI 是文件发现提示，不参与领取资格或金额计算；Root 固定后，链上不验证 URI 内容与 Root 是否匹配。URI 长度须为 1–256 字节。

首币 URI 在构造参数中写入；首币没有可更新的发射者身份。子币 URI 初始为空，只有当前持有该子币发射时 `launcherMemberId` 对应 MemberNFT 的地址可以更新。权限按每次调用时的 NFT 所有人检查，转移后随新持有人改变。URI 更新不改变 Root、开放轮次或领取账本。

## 资金安全边界

成功领取时先写入领取标记、该地址实际领取量和 Token 累计份额/金额，再将 Token 转给 `msg.sender`。转账失败时整笔交易回滚，不能留下已领取标记或部分账本更新。

Root 和份额账本没有管理员改写、暂停或资产取回入口。错误 Root 或份额总量不符可能导致部分资产永久无法领取；快照发布前必须独立核对 Root、正份额和 `Σshare = 1e18`。`NoCallback` 模式下将本合约作为子币 Distributor 不会写入该子币配置，故使用本合约分发子币时必须使用 Callback 模式。

函数、事件和错误 ABI 见 [`IAirdropDistributor.sol`](../../src/interfaces/distributor/IAirdropDistributor.sol)。只读查询返回配置状态、领取进度和当前余额；分页读取已配置 Token。具体字段及分页参数以接口声明为准。

## 验收

覆盖首币/子币配置隔离、回调鉴权、起始轮下限与当前轮边界、Merkle 资格、重复领取、动态余额比例、零份额与超剩余份额、转账失败原子性、URI 权限及 NFT 转移后的权限变化。
