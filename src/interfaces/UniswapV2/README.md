# Core 使用的 Uniswap V2 接口

本目录只声明 Core 使用的部分接口。发射代币时，[Launch](../../Launch.sol) 创建或复用社区代币与父币的交易对。[Stake](../../Stake.sol) 通过该交易对管理流动性质押和结算社区费用。

| 接口 | Core 如何使用 |
| --- | --- |
| [工厂](IUniswapV2Factory.sol) | Launch 查询和创建交易对。Stake 查询交易对及协议费接收地址 `feeTo`。 |
| [交易对](IUniswapV2Pair.sol) | Stake 读取代币顺序、储备、流动性凭证总量和 `kLast`，直接调用 `mint` 和 `burn` 添加或移除流动性。 |
| [路由器](IUniswapV2Router02.sol) | 结算社区费用时，Stake 查询报价，将取回的父币兑换成社区代币后一并销毁。 |

## 如何核对兼容性

交易所即使提供相同的接口，也可能采用不同的协议费算法。Stake 会预估交易对下次添加或移除流动性时增发的协议费凭证。这项预估会影响成员可取回的份额和社区费用的计算。

接入前应对照[质押规格](../../../docs/specs/04-stake.md)核对目标交易对的费率、`feeTo` 和 `kLast` 的含义，再按[外部依赖兼容性规格](https://github.com/LOVE20BSC/compatibility/blob/main/SPEC.md)验证目标网络上的实际交易结果。
