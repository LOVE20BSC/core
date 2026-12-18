# Core 治理与铸币集成测试

从 [MintRealIntegration.t.sol](MintRealIntegration.t.sol) 中的 `testRealIntegration_FullGovernanceFlow` 开始。两名成员分别提供流动性，第一名成员创建并推举提案。两人投票后，测试推进到下一阶段，核对成员铸造的治理激励和执行器铸造的提案激励。

## 在 Core 仓库根目录运行

按[仓库首页](../../README.md)准备环境，运行完整治理流程并查看调用记录。

```sh
forge test --match-path test/integration/MintRealIntegration.t.sol --match-test testRealIntegration_FullGovernanceFlow -vvvv
```

去掉 `--match-test` 和用例名可运行该文件的所有用例。核对金额时，按[激励复算示例](TEST_MATH_MODEL.md)对照首票预留、投票记录和铸造结果。

## 测试使用哪些合约

- **Core 合约**　`setUp` 部署本仓的 Phase、Launch、MemberNFT、Stake、Submit、Vote 和 Mint。Launch 创建首币。根父币另用 LOVE20Token 实例模拟。
- **外部交易所**　工厂、交易对和路由器由测试合约模拟。目标网络的交易所须另行[验证兼容性](../../src/interfaces/UniswapV2/README.md)。
- **提案执行器**　用例分别使用钱包和测试合约，核对铸造权限、接收地址、回调参数和失败回滚。

测试直接指定首批代币的接收地址。[部署脚本](../../script/deploy/DeployCore.s.sol)还会创建空投分发合约。调整测试部署顺序时，须同步核对 `setUp` 中预测的 MemberNFT、Vote 和 Mint 地址。

若要单独控制各轮的票数或加速权，参见 [Mint 模拟依赖测试](../MintIntegration.t.sol)。该文件使用真实的 Mint 合约，并通过模拟合约设定输入。
