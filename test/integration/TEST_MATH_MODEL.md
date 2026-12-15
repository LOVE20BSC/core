# Mint 合约测试用例数学模型

本文档独立于代码实现，纯粹基于业务逻辑描述激励计算的数学模型。测试用例将基于此模型计算期望值，并与合约实际运行结果对比验证。

## 1. 核心参数定义

### 1.1 配置参数
```
ROUND_REWARD_GOV_RATIO = 1e17                 // 治理激励池比例: 10%
ROUND_REWARD_PROPOSAL_RATIO = 1e17            // 提案激励池比例: 10%
PROPOSAL_REWARD_MIN_VOTE_RATIO = 5e16        // 提案资格阈值: 5%
```

### 1.2 Token 供应参数
```
MAX_SUPPLY = token.MAX_SUPPLY()
currentSupply = token.totalSupply()
totalRewardReserved = 已预留的激励总额
totalRewardMinted = 已铸造的激励总额
totalRewardCancelled = 已取消的激励总额
```

## 2. 可用激励计算

### 2.1 预留可用额
```
reservedAvailable = totalRewardReserved - totalRewardMinted - totalRewardCancelled
```

### 2.2 总可用激励
```
rewardAvailable = (MAX_SUPPLY - currentSupply) - reservedAvailable
```

## 3. 轮次激励池预留

每轮第一笔投票从当时的可用激励中预留两池。

### 3.1 治理激励池
```
govRewardAmount = rewardAvailable × (ROUND_REWARD_GOV_RATIO / 1e18)
                = rewardAvailable × 0.1
```

### 3.2 提案激励池
```
proposalRewardAmount = rewardAvailable × (ROUND_REWARD_PROPOSAL_RATIO / 1e18)
                     = rewardAvailable × 0.1
```

### 3.3 更新预留总额
```
totalRewardReserved += govRewardAmount + proposalRewardAmount
```

## 4. 治理激励计算（成员激励）

治理激励池分为两个子池：

### 4.1 投票激励池（Vote Pool）
```
votePoolAmount = govRewardAmount / 2
```

**注意**: 使用整数除法，奇数时向下取整，余数归入 boost 池

### 4.2 Boost 激励池（Boost Pool）
```
boostPoolAmount = govRewardAmount - votePoolAmount
```

### 4.3 成员投票激励
```
memberVotes = 成员在该轮的总投票数
totalVotes = 该轮所有成员的总投票数

voteReward = (votePoolAmount × memberVotes) / totalVotes
```

**注意**: 整数除法向下取整

### 4.4 成员 Boost 激励

#### 4.4.1 理论 Boost 激励
```
memberBoost = 成员在该轮的质押 boost 值
totalBoost = 该轮所有成员的总质押 boost 值

theoreticalBoost = (boostPoolAmount × memberBoost) / totalBoost
```

#### 4.4.2 实际 Boost 激励
```
boostReward = theoreticalBoost
```

Mint 侧不设输出倍数上限：加速池按理论份额全额铸出。反资本约束改由 Stake 的加速质押入口按单人本金上限校验，不在本合约内截断。

**池取消规则**:
- 如果 `totalBoost == 0`，轮次结束后任何人都可调用 `cancelUnusedBoostReward` 取消整个加速池的预留：
  ```
  totalRewardCancelled += boostPoolAmount
  ```

### 4.5 成员总激励
```
totalReward = voteReward + boostReward
```

## 5. 提案激励计算

### 5.1 提案资格判定

#### 5.1.1 最低票数阈值（向上取整）
```
minVotes = ceil(totalVotes × (PROPOSAL_REWARD_MIN_VOTE_RATIO / 1e18))
         = ceil(totalVotes × 0.05)
```

#### 5.1.2 提案是否合格
```
isEligible = (proposalVotes >= minVotes) AND (proposalVotes > 0)
```

### 5.2 单个达标提案激励
```
proposalReward = (proposalRewardAmount × proposalVotes) / totalVotes
```

### 5.3 未达标提案的预留释放

有票但未达标的提案可在轮末按相同公式逐项释放预留。全轮均未达标时，最后一项同时释放池中取整余数。

## 6. 治理权与加速份额

### 6.1 治理权和当轮可投票数
```
govPower = liquidityShares × promisedWaitingPhases
```

其中：
- `liquidityShares` 为尚未申请解锁的流动性质押份额
- `promisedWaitingPhases` 为承诺解锁期的阶段数

每次投票时，本轮已投加本次票数不得超过当前治理权。已经投出的票数照原数记录。

### 6.2 加速份额快照
```
memberBoost = Vote.voterBoost(tokenAddress, round, memberId)
```

Vote 在投票时读取 `Stake.boostPower` 并记录该轮加速份额。

## 7. 测试场景数学模型

### 场景 1: 简单两成员投票

**初始状态**:
```
MAX_SUPPLY = 1,000,000
currentSupply = 50,000
totalRewardReserved = 0
totalRewardMinted = 0
totalRewardCancelled = 0
```

**计算**:
```
rewardAvailable = (1,000,000 - 50,000) - 0 = 950,000
govRewardAmount = 950,000 × 0.1 = 95,000
proposalRewardAmount = 950,000 × 0.1 = 95,000

votePoolAmount = 95,000 / 2 = 47,500
boostPoolAmount = 95,000 - 47,500 = 47,500
```

**成员投票**:
```
member1: 100 votes, 5000 boost
member2: 60 votes, 3000 boost
totalVotes = 160
totalBoost = 8000
```

**成员 1 激励**:
```
voteReward1 = (47,500 × 100) / 160 = 29,687 (整数除法)
theoreticalBoost1 = (47,500 × 5000) / 8000 = 29,687
boostReward1 = theoreticalBoost1 = 29,687
totalReward1 = 29,687 + 29,687 = 59,374
```

**成员 2 激励**:
```
voteReward2 = (47,500 × 60) / 160 = 17,812 (整数除法)
theoreticalBoost2 = (47,500 × 3000) / 8000 = 17,812
boostReward2 = theoreticalBoost2 = 17,812
totalReward2 = 17,812 + 17,812 = 35,624
```

**验证比例**:
```
投票比例 = 100:60 = 5:3
激励比例 = 59,374:35,624 ≈ 5:3 ✓
```

### 场景 2: 5% 阈值边界

**投票分布**:
```
totalVotes = 480
proposal1: 24 votes (24/480 = 5.00%)
proposal2: 10 votes (10/480 = 2.08%)
proposal3: 446 votes (446/480 ≈ 92.92%)
```

**阈值计算**:
```
minVotes = ceil(480 × 0.05) = ceil(24.0) = 24
```

**资格判定**:
```
proposal1: 24 >= 24 → 合格 ✓
proposal2: 10 < 24 → 不合格 ✗
proposal3: 446 >= 24 → 合格 ✓
```

**激励分配** (假设 proposalRewardAmount = 95,000):
```
proposal1Reward = (95,000 × 24) / 480 = 4,750
proposal2Reward = 0
proposal2Cancelled = (95,000 × 10) / 480 = 1,979
proposal3Reward = (95,000 × 446) / 480 = 88,270
remainingReserve = 1
```

### 场景 3: Boost 按理论份额全额发放

**极端投票分布**:
```
member1: 10 votes, 9000 boost (高 boost 低投票)
member2: 90 votes, 1000 boost (低 boost 高投票)
totalVotes = 100
totalBoost = 10,000
```

**假设** govRewardAmount = 100,000:
```
votePoolAmount = 50,000
boostPoolAmount = 50,000
```

**成员 1**:
```
voteReward1 = (50,000 × 10) / 100 = 5,000
theoreticalBoost1 = (50,000 × 9000) / 10,000 = 45,000
boostReward1 = theoreticalBoost1 = 45,000
totalReward1 = 5,000 + 45,000 = 50,000
```

**成员 2**:
```
voteReward2 = (50,000 × 90) / 100 = 45,000
theoreticalBoost2 = (50,000 × 1000) / 10,000 = 5,000
boostReward2 = theoreticalBoost2 = 5,000
totalReward2 = 45,000 + 5,000 = 50,000
```

**总取消**:
```
totalCancelled = 0
```

### 场景 4: 池取消

#### 4.1 Boost 池取消
当 `totalBoost == 0` 时：
```
boostPoolCancelled = boostPoolAmount
totalRewardCancelled += boostPoolAmount
所有成员: boostReward = 0
```

#### 4.2 提案池取消
所有有票提案均未达标时，逐项调用 `cancelProposalReward`。最后一笔释放本提案的份额和取整尾差：
```
lastRelease = proposalRewardAmount - previouslyReleasedProposalShares
totalRewardCancelled += lastRelease
所有提案: proposalReward = 0
```

全轮各笔提案预留释放额之和等于原始提案池。

### 场景 5: 质押流转（Unstake 和 Re-stake）

**Round 1 质押**:
```
stakeLiquidity(5000 tokens, promisedWaitingPhases=1)
liquidityShares1 = f(5000) // 由 Uniswap Pair 计算
govPower1 = liquidityShares1 × 1
```

**投票**:
```
member1 votes: 100
```

**Unstake**:
```
unstakeLiquidity(全部)
liquidityShares = 0
```

**Round 2 重新质押**:
```
stakeLiquidity(3000 tokens, promisedWaitingPhases=1)
liquidityShares2 = f(3000) // 通常 < liquidityShares1
govPower2 = liquidityShares2 × 1
```

**投票**:
```
member1 votes: 60 (更少，因为质押少了)
```

**激励对比**:
```
由于 liquidityShares2 < liquidityShares1
且 govPower2 < govPower1
因此 round2Reward < round1Reward
```

### 场景 6: 重复铸造保护

**第一次铸造**:
```
_govMinted[tokenAddress][round][memberId] = false
mintGovReward(...) → 成功，铸造激励
_govMinted[tokenAddress][round][memberId] = true
```

**第二次铸造**:
```
_govMinted[tokenAddress][round][memberId] = true
mintGovReward(...) → revert MemberRewardAlreadyMinted(tokenAddress, round, memberId)
```

同理适用于提案激励：
```
_proposalMinted[tokenAddress][round][proposalId] = true
```

## 8. 精度和舍入规则

### 8.1 向上取整（Ceil）
- 提案最低票数阈值: `minVotes = ceil(totalVotes × 0.05)`

### 8.2 向下取整（Floor，整数除法）
- 所有激励分配计算使用整数除法
- 投票激励池: `votePoolAmount = govRewardAmount / 2`
- 成员投票激励: `voteReward = (votePoolAmount × memberVotes) / totalVotes`
- 提案激励按 `proposalReward = (proposalRewardAmount × proposalVotes) / totalVotes` 计算。
- Boost 理论值: `theoreticalBoost = (boostPoolAmount × memberBoost) / totalBoost`

### 8.3 精度损失（Dust）
各项份额向下取整后的尾差一般继续预留。全轮有票提案均未达标时，最后一笔逐项取消一并释放提案池尾差。

```
取整尾差 = 池总额 − 已结算份额 − 已处理的未达标份额
```

## 9. 测试验证原则

### 9.1 精确值验证
对于可精确计算的值，测试必须使用 `assertEq` 进行精确匹配：
```solidity
assertEq(actualValue, expectedValue, "描述");
```

### 9.2 比例验证
对于有精度损失的比例分配，验证相对比例关系：
```solidity
// 投票比例 100:60 = 5:3
assertEq(voteReward1 * 3, voteReward2 * 5, "Vote rewards should match 5:3 ratio");
```

### 9.3 等式验证
对于 Boost 激励的满额发放：
```solidity
assertEq(boostReward, theoreticalBoost, "Boost should be paid in full");
```

### 9.4 独立计算
测试中的期望值必须独立于合约代码计算，直接使用本文档中的数学公式。

## 10. 常见测试陷阱

### 10.1 ❌ 错误：只验证大小关系
```solidity
assertTrue(voteReward1 > voteReward2, "Member1 should get more");
```

### 10.2 ✅ 正确：验证精确比例
```solidity
uint256 expectedRatio = (memberVotes1 * 1e18) / memberVotes2;
uint256 actualRatio = (voteReward1 * 1e18) / voteReward2;
assertEq(actualRatio, expectedRatio, "Rewards should match vote ratio");
```

### 10.3 ❌ 错误：从合约读取期望值
```solidity
uint256 expected = mint.govRewardByMemberId(...); // 错误！
assertEq(actual, expected, "Should match");
```

### 10.4 ✅ 正确：独立计算期望值
```solidity
uint256 votePoolAmount = govRewardAmount / 2;
uint256 expected = (votePoolAmount * memberVotes) / totalVotes;
assertEq(actual, expected, "Should match calculated value");
```
