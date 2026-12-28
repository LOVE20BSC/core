// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Test} from "@forge-std/Test.sol";
import {Vm} from "@forge-std/Vm.sol";
import {Stake} from "../src/Stake.sol";
import {
    BoostStakeAbandonInfo,
    DexConfig,
    IStakeErrors,
    LiquidityStakeAbandonInfo
} from "../src/interfaces/IStake.sol";
import {LOVE20Token} from "../src/LOVE20Token.sol";
import {MemberNFT} from "../src/MemberNFT.sol";
import {MockLaunch, MockPhase, MockSubmit, MockVote} from "./utils/StakeMocks.sol";
import {RealV2Factory, RealV2Pair, RealV2Router} from "./compat/RealV2.sol";

contract StakeAbandonTest is Test {
    uint256 internal constant FEE_SETTLEMENT_RATIO = 1e15;
    uint256 internal constant SEED = 100_000e18;

    bytes32 internal constant BOOST_STAKE_ABANDONED_TOPIC =
        keccak256("BoostStakeAbandoned(address,uint256,uint256,address,uint256,uint256,uint256)");
    bytes32 internal constant LIQUIDITY_STAKE_ABANDONED_TOPIC = keccak256(
        "LiquidityStakeAbandoned(address,uint256,uint256,address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"
    );
    bytes32 internal constant FEE_RECLASSIFIED_TOPIC =
        keccak256("FeeReclassified(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)");
    bytes32 internal constant FEES_SETTLED_TOPIC =
        keccak256("FeesSettled(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)");

    struct BoostStakeAbandonedPayload {
        address caller;
        uint256 boostSharesBurned;
        uint256 totalBoostShares;
        uint256 totalBoostPower;
    }

    struct LiquidityStakeAbandonedPayload {
        address caller;
        uint256 promisedWaitingPhases;
        uint256 liquidityShares;
        uint256 lpToFeeLp;
        uint256 govPowerRemoved;
        uint256 totalLiquidityShares;
        uint256 totalWithdrawableLp;
        uint256 totalFeeLp;
        uint256 totalGovPower;
    }

    struct FeeReclassifiedPayload {
        uint256 feeLpAdded;
        uint256 withdrawableLpRemoved;
        uint256 totalFeeLp;
        uint256 totalWithdrawableLp;
        uint256 sqrtKOfLp;
        uint256 pairTotalSupply;
    }

    struct FeesSettledPayload {
        uint256 feeLpBurned;
        uint256 tokenBurned;
        uint256 parentTokenBurned;
        uint256 totalBurnedToken;
        uint256 totalParentTokenBurned;
        uint256 totalFeeLp;
    }

    struct HistoryFixture {
        uint256 roundOne;
        uint256 blockOne;
        uint256 roundTwo;
        uint256 blockTwo;
        uint256 stakerShares;
        uint256 stakerLpToFee;
        uint256 otherShares;
        uint256 otherLpToFee;
    }

    struct LiquiditySnapshot {
        uint256 totalLiquidityShares;
        uint256 totalLp;
        uint256 withdrawableLp;
        uint256 feeLp;
        uint256 totalBoostShares;
        uint256 liquidityShares;
        uint256 promisedWaitingPhases;
        uint256 govPower;
        uint256 totalGovPower;
        uint256 totalGovPowerAdded;
        uint256 totalGovPowerRemoved;
        uint256 liquidityPrincipal;
        uint256 pairTotalSupply;
        uint256 pairStakeLp;
        uint256 tokenTotalSupply;
        uint256 lpToFee;
    }

    struct BoostSnapshot {
        uint256 liquidityShares;
        uint256 boostShares;
        uint256 promisedWaitingPhases;
        uint256 firstGovPowerRound;
        uint256 govPower;
        uint256 totalGovPower;
        uint256 boostPower;
        uint256 totalBoostPower;
        uint256 totalBoostPowerAdded;
        uint256 totalBoostPowerRemoved;
        uint256 totalBoostShares;
        uint256 tokenTotalSupply;
        uint256 stakeTokenBalance;
        uint256 lastMajorStakeRound;
    }

    Stake internal stake;
    MemberNFT internal nft;
    MockPhase internal phase;
    MockVote internal vote;
    MockSubmit internal mockSubmit;
    MockLaunch internal launch;
    RealV2Factory internal factory;
    RealV2Router internal router;
    RealV2Pair internal pair;
    LOVE20Token internal token;
    LOVE20Token internal parent;

    address internal staker = makeAddr("staker");
    address internal other = makeAddr("other");
    address internal stranger = makeAddr("stranger");
    uint256 internal memberId;
    uint256 internal otherMemberId;

    function setUp() public {
        phase = new MockPhase();
        phase.setPhase(1);
        vote = new MockVote();
        mockSubmit = new MockSubmit();
        vote.setSubmitAddress(address(mockSubmit));
        launch = new MockLaunch();
        factory = new RealV2Factory();
        router = new RealV2Router(address(factory));

        parent = new LOVE20Token(
            "Parent Token", "PARENT", 1_000_000e18, 2_000_000e18, address(this), address(this), address(this)
        );
        token = new LOVE20Token(
            "Child Token", "CHILD", 1_000_000e18, 2_000_000e18, address(this), address(this), address(parent)
        );
        launch.register(address(token));

        factory.createPair(address(token), address(parent));
        pair = RealV2Pair(factory.getPair(address(token), address(parent)));

        nft = new MemberNFT(1e8, 7, 10, 32, address(parent));
        stake = new Stake(
            address(phase),
            address(nft),
            address(vote),
            address(launch),
            DexConfig({
                router: address(router),
                pairFactory: address(factory),
                swapFeeForLpRatio: 25e14,
                swapFeeForProtocolRatio: 5e14
            }),
            1,
            100,
            FEE_SETTLEMENT_RATIO,
            2,
            5
        );

        token.transfer(address(pair), SEED);
        parent.transfer(address(pair), SEED);
        pair.mint(address(this));

        token.transfer(staker, 200_000e18);
        parent.transfer(staker, 200_000e18);
        token.transfer(other, 200_000e18);
        parent.transfer(other, 200_000e18);

        vm.startPrank(staker);
        parent.approve(address(nft), type(uint256).max);
        (memberId,) = nft.mint("staker");
        vm.stopPrank();

        vm.startPrank(other);
        parent.approve(address(nft), type(uint256).max);
        (otherMemberId,) = nft.mint("other");
        vm.stopPrank();
    }

    // ============ Fixture helpers ============

    function _stakeLiquidity(
        address owner,
        uint256 memberId_,
        uint256 tokenAmount,
        uint256 parentAmount,
        uint256 promisedWaitingPhases
    ) internal returns (uint256 govPowerAdded, uint256 liquiditySharesAdded) {
        vm.startPrank(owner);
        token.approve(address(stake), type(uint256).max);
        parent.approve(address(stake), type(uint256).max);
        (govPowerAdded, liquiditySharesAdded) = stake.stakeLiquidity(
            address(token), tokenAmount, parentAmount, promisedWaitingPhases, memberId_, type(uint256).max
        );
        vm.stopPrank();
    }

    function _stakeBoost(address owner, uint256 memberId_, uint256 boostAmount, uint256 promisedWaitingPhases)
        internal
    {
        vm.startPrank(owner);
        token.approve(address(stake), type(uint256).max);
        stake.stakeBoost(address(token), boostAmount, promisedWaitingPhases, memberId_, type(uint256).max);
        vm.stopPrank();
    }

    function _memberStake(uint256 memberId_)
        internal
        view
        returns (
            uint256 liquidityShares,
            uint256 boostShares,
            uint256 promisedWaitingPhases,
            uint256 unlockRequestPhase,
            uint256 tokenAmountForLiquidity,
            uint256 parentTokenAmountForLiquidity,
            uint256 firstGovPowerRound
        )
    {
        return stake.memberStake(address(token), memberId_);
    }

    function _withdrawableLp() internal view returns (uint256 withdrawableLp) {
        (,, withdrawableLp,,,,,) = stake.totalStake(address(token));
    }

    function _feeLp() internal view returns (uint256 feeLp) {
        (,,, feeLp,,,,) = stake.totalStake(address(token));
    }

    function _totalLiquidityShares() internal view returns (uint256 totalLiquidityShares) {
        (totalLiquidityShares,,,,,,,) = stake.totalStake(address(token));
    }

    function _totalBoostShares() internal view returns (uint256 totalBoostShares) {
        (,,,, totalBoostShares,,,) = stake.totalStake(address(token));
    }

    function _totalLp() internal view returns (uint256 totalLp) {
        (, totalLp,,,,,,) = stake.totalStake(address(token));
    }

    function _findLog(Vm.Log[] memory logs, bytes32 topic) internal view returns (Vm.Log memory) {
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(stake) && logs[i].topics.length > 0 && logs[i].topics[0] == topic) {
                return logs[i];
            }
        }
        revert("log not found");
    }

    function _logIndex(Vm.Log[] memory logs, bytes32 topic) internal view returns (uint256) {
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(stake) && logs[i].topics.length > 0 && logs[i].topics[0] == topic) {
                return i;
            }
        }
        return type(uint256).max;
    }

    function _countLogs(Vm.Log[] memory logs, bytes32 topic) internal view returns (uint256 count) {
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == address(stake) && logs[i].topics.length > 0 && logs[i].topics[0] == topic) {
                count++;
            }
        }
    }

    function _snapshotLiquidity(uint256 memberId_) internal view returns (LiquiditySnapshot memory snapshot) {
        (snapshot.totalLiquidityShares, snapshot.totalLp, snapshot.withdrawableLp, snapshot.feeLp, snapshot.totalBoostShares,,,)
        = stake.totalStake(address(token));
        (snapshot.liquidityShares, , snapshot.promisedWaitingPhases,,,, ) = _memberStake(memberId_);
        uint256 round = phase.currentPhase();
        snapshot.govPower = stake.govPower(address(token), round, memberId_);
        snapshot.totalGovPower = stake.totalGovPower(address(token), round);
        snapshot.totalGovPowerAdded = stake.totalGovPowerAdded(address(token), round);
        snapshot.totalGovPowerRemoved = stake.totalGovPowerRemoved(address(token), round);
        snapshot.liquidityPrincipal = stake.liquidityTokenAmount(address(token));
        snapshot.pairTotalSupply = pair.totalSupply();
        snapshot.pairStakeLp = pair.balanceOf(address(stake));
        snapshot.tokenTotalSupply = token.totalSupply();
        if (snapshot.totalLiquidityShares != 0) {
            snapshot.lpToFee = snapshot.liquidityShares * snapshot.withdrawableLp / snapshot.totalLiquidityShares;
        }
    }

    function _snapshotBoost(uint256 memberId_) internal view returns (BoostSnapshot memory snapshot) {
        (
            snapshot.liquidityShares,
            snapshot.boostShares,
            snapshot.promisedWaitingPhases,
            ,
            ,
            ,
            snapshot.firstGovPowerRound
        ) = _memberStake(memberId_);
        uint256 round = phase.currentPhase();
        snapshot.govPower = stake.govPower(address(token), round, memberId_);
        snapshot.totalGovPower = stake.totalGovPower(address(token), round);
        snapshot.boostPower = stake.boostPower(address(token), round, memberId_);
        snapshot.totalBoostPower = stake.totalBoostPower(address(token), round);
        snapshot.totalBoostPowerAdded = stake.totalBoostPowerAdded(address(token), round);
        snapshot.totalBoostPowerRemoved = stake.totalBoostPowerRemoved(address(token), round);
        snapshot.totalBoostShares = _totalBoostShares();
        snapshot.tokenTotalSupply = token.totalSupply();
        snapshot.stakeTokenBalance = token.balanceOf(address(stake));
        snapshot.lastMajorStakeRound = stake.lastMajorStakeRound(address(token), memberId_);
    }

    function _assertNoMemberStake(uint256 memberId_) internal view {
        (
            uint256 liquidityShares,
            uint256 boostShares,
            uint256 promisedWaitingPhases,
            uint256 unlockRequestPhase,
            uint256 tokenAmountForLiquidity,
            uint256 parentTokenAmountForLiquidity,
            uint256 firstGovPowerRound
        ) = _memberStake(memberId_);
        assertEq(liquidityShares, 0, "liquidityShares must be cleared");
        assertEq(boostShares, 0, "boostShares must be cleared");
        assertEq(promisedWaitingPhases, 0, "promisedWaitingPhases must be cleared");
        assertEq(unlockRequestPhase, 0, "unlockRequestPhase must be cleared");
        assertEq(tokenAmountForLiquidity, 0, "tokenAmountForLiquidity must be cleared");
        assertEq(parentTokenAmountForLiquidity, 0, "parentTokenAmountForLiquidity must be cleared");
        assertEq(firstGovPowerRound, 0, "firstGovPowerRound must be cleared");
    }

    // ============ Abandon boost stake ============

    function testAbandonBoostStakeBurnsBoostAndPreservesGovernance() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        _stakeBoost(staker, memberId, 100e18, 3);
        BoostSnapshot memory before = _snapshotBoost(memberId);
        assertEq(before.boostShares, 100e18, "boost opened");
        assertEq(before.totalBoostShares, before.boostShares, "one boost staker");
        assertEq(before.totalBoostPower, before.boostShares, "boost power equals shares");

        vm.prank(staker);
        stake.abandonBoostStake(address(token), memberId);
        BoostSnapshot memory afterState = _snapshotBoost(memberId);

        assertEq(afterState.liquidityShares, before.liquidityShares, "liquidity shares unchanged");
        assertEq(afterState.boostShares, 0, "boost shares cleared");
        assertEq(afterState.promisedWaitingPhases, before.promisedWaitingPhases, "promised phases unchanged");
        assertEq(afterState.firstGovPowerRound, before.firstGovPowerRound, "first gov power round unchanged");
        assertEq(afterState.lastMajorStakeRound, before.lastMajorStakeRound, "merge wait kept");
        assertEq(afterState.govPower, before.govPower, "gov power unchanged");
        assertEq(afterState.totalGovPower, before.totalGovPower, "total gov power unchanged");
        assertEq(afterState.boostPower, 0, "boost power cleared");
        assertEq(afterState.totalBoostPower, before.totalBoostPower - before.boostShares, "total boost power reduced");
        assertEq(
            afterState.totalBoostPowerRemoved,
            before.totalBoostPowerRemoved + before.boostShares,
            "removed ledger increased"
        );
        assertEq(afterState.totalBoostPowerAdded, before.totalBoostPowerAdded, "added ledger unchanged");
        assertEq(afterState.totalBoostShares, before.totalBoostShares - before.boostShares, "total boost shares reduced");
        assertEq(afterState.tokenTotalSupply, before.tokenTotalSupply - before.boostShares, "community tokens burned");
        assertEq(
            afterState.stakeTokenBalance,
            before.stakeTokenBalance - before.boostShares,
            "stake balance reduced"
        );
        assertEq(token.totalSupply(), before.tokenTotalSupply - before.boostShares, "burned token supply");
    }

    function testAbandonBoostStakeEmitsExactEvent() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        _stakeBoost(staker, memberId, 100e18, 3);
        _stakeLiquidity(other, otherMemberId, 30_000e18, 30_000e18, 5);
        _stakeBoost(other, otherMemberId, 200e18, 5);
        phase.setPhase(2);

        uint256 round = phase.currentPhase();
        BoostSnapshot memory stakerBefore = _snapshotBoost(memberId);
        BoostSnapshot memory otherBefore = _snapshotBoost(otherMemberId);
        assertEq(stakerBefore.boostShares, 100e18, "staker boost position");
        assertEq(otherBefore.boostShares, 200e18, "other boost position");
        assertEq(stakerBefore.totalBoostShares, 300e18, "two boost positions tracked");

        vm.recordLogs();
        vm.prank(staker);
        stake.abandonBoostStake(address(token), memberId);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        BoostSnapshot memory afterState = _snapshotBoost(memberId);

        assertEq(_countLogs(logs, BOOST_STAKE_ABANDONED_TOPIC), 1, "exactly one boost abandon event");
        Vm.Log memory log = _findLog(logs, BOOST_STAKE_ABANDONED_TOPIC);
        assertEq(log.topics[1], bytes32(uint256(uint160(address(token)))), "token topic");
        assertEq(uint256(log.topics[2]), round, "round topic");
        assertEq(uint256(log.topics[3]), memberId, "memberId topic");
        BoostStakeAbandonedPayload memory payload = abi.decode(log.data, (BoostStakeAbandonedPayload));
        assertEq(payload.caller, staker, "caller");
        assertEq(payload.boostSharesBurned, 100e18, "burned");
        assertEq(payload.totalBoostShares, 200e18, "event total boost shares");
        assertEq(payload.totalBoostPower, 200e18, "event total boost power");
        assertEq(payload.totalBoostShares, afterState.totalBoostShares, "remaining other boost shares");
        assertEq(payload.totalBoostPower, afterState.totalBoostPower, "remaining other boost power");
    }


    function testAbandonBoostStakeRevertsWithNoBoost() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);

        vm.prank(staker);
        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.NoStakedBoost.selector, address(token), memberId));
        stake.abandonBoostStake(address(token), memberId);
    }

    function testAbandonBoostStakeRevertsForNonOwner() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        _stakeBoost(staker, memberId, 100e18, 3);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.NotMemberOwner.selector, memberId));
        stake.abandonBoostStake(address(token), memberId);

        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.NotMemberOwner.selector, memberId));
        stake.abandonLiquidityStake(address(token), memberId);
    }

    function testAbandonLiquidityStakeRevertsWithNoLiquidity() external {
        vm.prank(staker);
        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.NoStakedLiquidity.selector, address(token), memberId));
        stake.abandonLiquidityStake(address(token), memberId);
    }

    // ============ Abandon liquidity stake ============

    function testAbandonLiquidityStakeConvertsWithdrawableLpToFeeLp() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        LiquiditySnapshot memory before = _snapshotLiquidity(memberId);
        assertEq(before.feeLp, 0, "no fee before");
        assertEq(before.lpToFee, before.withdrawableLp, "single staker owns all withdrawable LP");
        assertEq(before.liquidityPrincipal, 20_000e18, "principal ledger before");

        vm.prank(staker);
        stake.abandonLiquidityStake(address(token), memberId);
        LiquiditySnapshot memory afterState = _snapshotLiquidity(memberId);

        _assertNoMemberStake(memberId);
        assertEq(stake.lastMajorStakeRound(address(token), memberId), 0, "last major stake cleared");
        assertEq(afterState.totalLiquidityShares, 0, "total liquidity shares cleared");
        assertEq(afterState.totalLp, before.totalLp, "total LP unchanged");
        assertEq(afterState.withdrawableLp, before.withdrawableLp - before.lpToFee, "withdrawable reduced");
        assertEq(afterState.feeLp, before.feeLp + before.lpToFee, "fee LP increased");
        assertEq(afterState.totalBoostShares, before.totalBoostShares, "boost shares untouched");
        assertEq(afterState.govPower, 0, "member gov power cleared");
        assertEq(afterState.totalGovPower, 0, "total gov power cleared");
        assertEq(afterState.totalGovPowerRemoved, before.govPower, "gov power removed ledger");
        assertEq(afterState.totalGovPowerAdded, before.totalGovPowerAdded, "added ledger unchanged");
        assertEq(afterState.liquidityPrincipal, 0, "principal ledger cleared");
        assertEq(afterState.pairTotalSupply, before.pairTotalSupply, "pair supply unchanged by conversion");
        assertEq(afterState.pairStakeLp, before.pairStakeLp, "LP stays with Stake");
        assertEq(afterState.tokenTotalSupply, before.tokenTotalSupply, "community token supply unchanged");
    }

    function testAbandonLiquidityStakeEmitsExactEvent() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        _stakeLiquidity(other, otherMemberId, 30_000e18, 30_000e18, 5);
        token.transfer(address(pair), 100e18);
        parent.transfer(address(pair), 100e18);
        pair.sync();
        phase.setPhase(2);

        uint256 round = phase.currentPhase();
        LiquiditySnapshot memory before = _snapshotLiquidity(memberId);
        LiquiditySnapshot memory otherBefore = _snapshotLiquidity(otherMemberId);
        uint256 settlementUnit = pair.totalSupply() * FEE_SETTLEMENT_RATIO / 1e18;
        assertGt(before.liquidityShares, 0, "staker liquidity position");
        assertGt(otherBefore.liquidityShares, 0, "other liquidity position");
        assertEq(
            before.totalLiquidityShares,
            before.liquidityShares + otherBefore.liquidityShares,
            "two liquidity positions tracked"
        );
        assertGt(before.feeLp, 0, "reclassified fee is nonzero");
        assertLt(before.feeLp, settlementUnit, "reclassified fee stays below settlement unit");

        vm.recordLogs();
        vm.prank(staker);
        stake.abandonLiquidityStake(address(token), memberId);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        LiquiditySnapshot memory afterState = _snapshotLiquidity(memberId);

        assertEq(_countLogs(logs, LIQUIDITY_STAKE_ABANDONED_TOPIC), 1, "exactly one liquidity abandon event");
        assertEq(_countLogs(logs, FEE_RECLASSIFIED_TOPIC), 1, "fee reclassified event emitted");
        assertEq(_countLogs(logs, FEES_SETTLED_TOPIC), 0, "no settlement below threshold");
        Vm.Log memory log = _findLog(logs, LIQUIDITY_STAKE_ABANDONED_TOPIC);
        assertEq(log.topics[1], bytes32(uint256(uint160(address(token)))), "token topic");
        assertEq(uint256(log.topics[2]), round, "round topic");
        assertEq(uint256(log.topics[3]), memberId, "memberId topic");
        LiquidityStakeAbandonedPayload memory payload = abi.decode(log.data, (LiquidityStakeAbandonedPayload));
        assertEq(payload.caller, staker, "caller");
        assertEq(payload.promisedWaitingPhases, before.promisedWaitingPhases, "promised phases");
        assertEq(payload.liquidityShares, before.liquidityShares, "liquidity shares");
        assertEq(payload.lpToFeeLp, before.lpToFee, "lp to fee");
        assertEq(payload.govPowerRemoved, before.govPower, "gov power removed");
        assertEq(payload.totalLiquidityShares, afterState.totalLiquidityShares, "event total liquidity shares");
        assertEq(payload.totalWithdrawableLp, afterState.withdrawableLp, "event total withdrawable");
        assertEq(payload.totalFeeLp, afterState.feeLp, "event total fee");
        assertEq(payload.totalGovPower, afterState.totalGovPower, "event total gov power");
        assertEq(payload.totalLiquidityShares, otherBefore.liquidityShares, "only staker liquidity shares removed");
        assertGt(payload.liquidityShares, 0, "liquidity shares nonzero");
        assertGt(payload.lpToFeeLp, 0, "lp to fee nonzero");
        assertGt(payload.govPowerRemoved, 0, "gov power removed nonzero");
        assertGt(payload.totalLiquidityShares, 0, "remaining liquidity shares nonzero");
        assertGt(payload.totalWithdrawableLp, 0, "remaining withdrawable nonzero");
        assertGt(payload.totalFeeLp, 0, "total fee nonzero");
        assertGt(payload.totalGovPower, 0, "remaining gov power nonzero");
    }


    function testAbandonLiquidityStakeRevertsWhileBoostSharesRemain() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        _stakeBoost(staker, memberId, 100e18, 3);

        (uint256 liquiditySharesBefore, uint256 boostSharesBefore,,,,,) = _memberStake(memberId);
        uint256 totalLiquiditySharesBefore = _totalLiquidityShares();
        uint256 totalLpBefore = _totalLp();
        uint256 withdrawableBefore = _withdrawableLp();
        uint256 feeBefore = _feeLp();

        vm.prank(staker);
        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.BoostStakeNotCleared.selector, address(token), memberId));
        stake.abandonLiquidityStake(address(token), memberId);

        (uint256 liquiditySharesAfter, uint256 boostSharesAfter,,,,,) = _memberStake(memberId);
        assertEq(liquiditySharesAfter, liquiditySharesBefore, "liquidity shares unchanged");
        assertEq(boostSharesAfter, boostSharesBefore, "boost shares unchanged");
        assertEq(_totalLiquidityShares(), totalLiquiditySharesBefore, "total shares unchanged");
        assertEq(_totalLp(), totalLpBefore, "total LP unchanged");
        assertEq(_withdrawableLp(), withdrawableBefore, "withdrawable unchanged");
        assertEq(_feeLp(), feeBefore, "fee unchanged");

        vm.prank(staker);
        stake.abandonBoostStake(address(token), memberId);
        vm.prank(staker);
        stake.abandonLiquidityStake(address(token), memberId);
        _assertNoMemberStake(memberId);
        assertEq(_totalLiquidityShares(), 0, "liquidity cleared after both abandons");
    }

    function testAbandonStakeRejectsUnlockingPositions() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        _stakeBoost(staker, memberId, 100e18, 3);
        vm.prank(staker);
        stake.unstake(address(token), memberId);

        vm.prank(staker);
        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.UnstakeAlreadyRequested.selector, address(token), memberId));
        stake.abandonBoostStake(address(token), memberId);

        vm.prank(staker);
        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.UnstakeAlreadyRequested.selector, address(token), memberId));
        stake.abandonLiquidityStake(address(token), memberId);
    }

    function testAbandonStakeAllowedAfterCurrentRoundVoteOrSubmit() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        _stakeBoost(staker, memberId, 100e18, 3);
        _stakeLiquidity(other, otherMemberId, 20_000e18, 20_000e18, 3);

        uint256 round = phase.currentPhase();
        vote.setVoteAmount(address(token), round, memberId, 1);
        mockSubmit.setProposalIdBySubmitter(address(token), round, otherMemberId, 1);
        uint256 stakerGovPowerBefore = stake.govPower(address(token), round, memberId);
        uint256 otherGovPowerBefore = stake.govPower(address(token), round, otherMemberId);
        uint256 totalGovPowerBefore = stake.totalGovPower(address(token), round);

        vm.prank(staker);
        stake.abandonBoostStake(address(token), memberId);

        vm.prank(other);
        stake.abandonLiquidityStake(address(token), otherMemberId);

        (uint256 liquiditySharesAfter, uint256 boostSharesAfter,,,,,) = _memberStake(memberId);
        assertGt(liquiditySharesAfter, 0, "boost abandon keeps liquidity after vote");
        assertEq(boostSharesAfter, 0, "boost abandon allowed after vote");
        assertEq(stake.govPower(address(token), round, memberId), stakerGovPowerBefore, "boost abandon keeps gov power");
        assertEq(stake.boostPower(address(token), round, memberId), 0, "boost power cleared after vote");
        assertEq(stake.govPower(address(token), round, otherMemberId), 0, "submitter gov power cleared");
        assertEq(
            stake.totalGovPower(address(token), round),
            totalGovPowerBefore - otherGovPowerBefore,
            "total gov power reduced"
        );
        assertEq(_totalLiquidityShares(), 20_000e18, "only other member liquidity removed");
        assertEq(vote.voteAmountByMemberId(address(token), round, memberId), 1, "cast vote record kept");
        assertEq(
            mockSubmit.proposalIdBySubmitterId(address(token), round, otherMemberId),
            1,
            "submitted proposal kept"
        );
    }

    function testAbandonLiquidityStakeAllowedAfterBoostAbandonedAndTinyRestakeDoesNotReviveBoost() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        _stakeBoost(staker, memberId, 100e18, 3);
        uint256 round = phase.currentPhase();

        vm.prank(staker);
        stake.abandonBoostStake(address(token), memberId);
        assertEq(stake.boostPower(address(token), round, memberId), 0, "boost power cleared before liquidity abandon");

        vm.prank(staker);
        stake.abandonLiquidityStake(address(token), memberId);
        _assertNoMemberStake(memberId);

        phase.setPhase(round + 1);
        (uint256 govPowerAdded, uint256 liquiditySharesAdded) = _stakeLiquidity(staker, memberId, 1e15, 1e15, 3);
        assertGt(liquiditySharesAdded, 0, "tiny liquidity stake minted shares");
        assertEq(stake.govPower(address(token), round + 1, memberId), govPowerAdded, "new gov power is fresh");
        assertEq(stake.boostPower(address(token), round + 1, memberId), 0, "old boost power does not revive");
        (uint256 liquiditySharesAfter, uint256 boostSharesAfter,,,,,) = _memberStake(memberId);
        assertEq(liquiditySharesAfter, liquiditySharesAdded, "new shares recorded");
        assertEq(boostSharesAfter, 0, "no boost shares revived");
    }

    function testAbandonedLiquidityIsSettledByExistingFeeRules() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        _stakeBoost(staker, memberId, 100e18, 3);
        vm.prank(staker);
        stake.abandonBoostStake(address(token), memberId);
        assertEq(stake.totalBurnedToken(address(token)), 100e18, "abandoned boost burned");
        assertEq(stake.totalParentTokenBurned(address(token)), 0, "boost uses only community tokens");

        vm.prank(staker);
        stake.abandonLiquidityStake(address(token), memberId);
        assertEq(stake.totalBurnedToken(address(token)), 100e18, "converted LP pending settlement");
        assertEq(stake.totalParentTokenBurned(address(token)), 0, "parent tokens pending settlement");

        uint256 feeLpAfterAbandon = _feeLp();
        uint256 pairSupplyBefore = pair.totalSupply();
        uint256 settlementUnit = pairSupplyBefore * FEE_SETTLEMENT_RATIO / 1e18;
        assertGe(feeLpAfterAbandon, settlementUnit, "fee LP reaches settlement unit");
        assertGt(settlementUnit, 0, "settlement unit positive");

        vm.recordLogs();
        stake.settleFees(address(token));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(pair.totalSupply(), pairSupplyBefore - settlementUnit, "fee settlement burns one settlement unit");
        assertEq(_feeLp(), feeLpAfterAbandon - settlementUnit, "fee bucket reduced");
        (,,, uint256 totalFeeLpAfter, , , ,) = stake.totalStake(address(token));
        assertEq(totalFeeLpAfter, feeLpAfterAbandon - settlementUnit, "totalFeeLp after settlement");
        FeesSettledPayload memory settled = abi.decode(_findLog(logs, FEES_SETTLED_TOPIC).data, (FeesSettledPayload));
        assertGt(settled.tokenBurned, 0, "community token burned");
        assertGt(settled.parentTokenBurned, 0, "parent token swapped");
        assertEq(stake.totalBurnedToken(address(token)), 100e18 + settled.tokenBurned, "boost and LP burns");
        assertEq(stake.totalParentTokenBurned(address(token)), settled.parentTokenBurned, "settled LP parent amount");

        uint256 feeAfterFirstSettlement = _feeLp();
        stake.settleFees(address(token));
        assertEq(_feeLp(), feeAfterFirstSettlement, "one settlement per community per round");
    }

    function _prepareWithdrawalWithFees() private {
        _stakeLiquidity(staker, memberId, 10_000e18, 10_000e18, 1);
        _stakeBoost(staker, memberId, 1e18, 1);
        _stakeLiquidity(other, otherMemberId, 1000e18, 1000e18, 1);
        vm.prank(other);
        stake.abandonLiquidityStake(address(token), otherMemberId);
        vm.prank(staker);
        stake.unstake(address(token), memberId);
        phase.setPhase(3);
        assertEq(_feeLp(), 1000e18);
    }

    function testSettlementFailureAllowsWithdrawalAndSameRoundRetry() external {
        _prepareWithdrawalWithFees();
        uint256 feeBefore = _feeLp();
        uint256 beforeToken = token.balanceOf(staker);
        uint256 beforeParent = parent.balanceOf(staker);
        uint256 lpBefore = pair.balanceOf(address(stake));
        vm.mockCallRevert(address(router), abi.encodeWithSelector(router.swapExactTokensForTokens.selector), hex"1234");
        vm.expectRevert(bytes(hex"1234"));
        stake.settleFees(address(token));
        assertEq(pair.balanceOf(address(stake)), lpBefore, "LP burn rolled back");
        assertEq(_feeLp(), feeBefore);
        assertEq(stake.totalParentTokenBurned(address(token)), 0);

        vm.prank(staker);
        stake.withdraw(address(token), memberId, type(uint256).max);
        assertEq(token.balanceOf(staker) - beforeToken, 10_001e18);
        assertEq(parent.balanceOf(staker) - beforeParent, 10_000e18);
        assertEq(_feeLp(), feeBefore);
        assertEq(stake.totalBurnedToken(address(token)), 0);
        _assertNoMemberStake(memberId);
        vm.clearMockedCalls();
        uint256 unit = pair.totalSupply() * FEE_SETTLEMENT_RATIO / 1e18;
        vm.prank(stranger);
        stake.settleFees(address(token));
        assertEq(_feeLp(), feeBefore - unit, "retry processes exactly one unit");
        assertGt(stake.totalBurnedToken(address(token)), 0);
        stake.settleFees(address(token));
        assertEq(_feeLp(), feeBefore - unit, "one success per round");
    }

    function testAbandonLiquidityDoesNotSettleExistingFees() external {
        _stakeLiquidity(staker, memberId, 10_000e18, 10_000e18, 1);
        _stakeLiquidity(other, otherMemberId, 1000e18, 1000e18, 1);
        vm.prank(other);
        stake.abandonLiquidityStake(address(token), otherMemberId);
        vm.prank(staker);
        stake.abandonLiquidityStake(address(token), memberId);
        assertEq(_feeLp(), 11_000e18, "abandon moves only the member LP");
        assertEq(stake.totalBurnedToken(address(token)), 0);
    }

    function testMemberRedemptionFailureStillRollsBackTheWholeWithdrawal() external {
        _prepareWithdrawalWithFees();
        uint256 lpBefore = _totalLp();
        bytes memory reason = abi.encodeWithSignature("Error(string)", "member redemption unavailable");
        vm.mockCallRevert(address(pair), abi.encodeCall(pair.burn, (staker)), reason);
        vm.prank(staker);
        vm.expectRevert(reason);
        stake.withdraw(address(token), memberId, type(uint256).max);
        assertEq(pair.balanceOf(address(stake)), lpBefore);
        assertEq(_feeLp(), 1000e18);
        assertEq(stake.totalBurnedToken(address(token)), 0);
        assertTrue(stake.canWithdraw(address(token), memberId));
    }

    function testConvertedFeeLpBelowSettlementUnitStaysInFeeBucket() external {
        _stakeLiquidity(staker, memberId, 1e12, 1e12, 3);
        vm.prank(staker);
        stake.abandonLiquidityStake(address(token), memberId);

        uint256 feeLpBefore = _feeLp();
        uint256 settlementUnit = pair.totalSupply() * FEE_SETTLEMENT_RATIO / 1e18;
        assertGt(settlementUnit, feeLpBefore, "converted fee LP below settlement unit");

        uint256 pairSupplyBefore = pair.totalSupply();
        stake.settleFees(address(token));
        assertEq(_feeLp(), feeLpBefore, "below-threshold fee LP stays in bucket");
        assertEq(pair.totalSupply(), pairSupplyBefore, "no LP burned below threshold");
    }

    function testAbandonLiquidityReclassifiesFeesBeforeConverting() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        token.transfer(address(pair), 1_000e18);
        parent.transfer(address(pair), 1_000e18);
        pair.sync();

        uint256 totalLpBefore;
        uint256 withdrawablePreview;
        uint256 feePreview;
        uint256 expectedLpToFee;
        {
            (uint256 totalShares, uint256 totalLp, uint256 withdrawable, uint256 fee, , , ,) =
                stake.totalStake(address(token));
            (uint256 memberShares,,,,,,) = _memberStake(memberId);
            totalLpBefore = totalLp;
            withdrawablePreview = withdrawable;
            feePreview = fee;
            expectedLpToFee = memberShares * withdrawablePreview / totalShares;
        }
        uint256 pairSupplyBefore = pair.totalSupply();
        uint256 stakeLpBefore = pair.balanceOf(address(stake));
        uint256 settlementUnit = pairSupplyBefore * FEE_SETTLEMENT_RATIO / 1e18;
        assertGt(feePreview, 0, "pool growth reclassified as fee LP");
        assertGe(feePreview, settlementUnit, "reclassified fee reaches settlement unit");
        assertGt(expectedLpToFee, 0, "member LP share positive");
        assertEq(totalLpBefore, withdrawablePreview + feePreview, "preview preserves total LP");

        vm.recordLogs();
        vm.prank(staker);
        stake.abandonLiquidityStake(address(token), memberId);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        LiquiditySnapshot memory afterState = _snapshotLiquidity(memberId);

        assertEq(_countLogs(logs, FEE_RECLASSIFIED_TOPIC), 1, "exactly one fee reclassification event");
        assertEq(_countLogs(logs, FEES_SETTLED_TOPIC), 0, "abandon does not settle fees");
        assertEq(_countLogs(logs, LIQUIDITY_STAKE_ABANDONED_TOPIC), 1, "exactly one liquidity abandon event");

        {
            uint256 reclassifiedIndex = _logIndex(logs, FEE_RECLASSIFIED_TOPIC);
            uint256 abandonIndex = _logIndex(logs, LIQUIDITY_STAKE_ABANDONED_TOPIC);
            assertLt(reclassifiedIndex, abandonIndex, "reclassification precedes liquidity abandon");
        }
        {
            FeeReclassifiedPayload memory reclassified =
                abi.decode(_findLog(logs, FEE_RECLASSIFIED_TOPIC).data, (FeeReclassifiedPayload));
            assertEq(reclassified.feeLpAdded, feePreview, "reclassified fee LP");
            assertEq(
                reclassified.withdrawableLpRemoved, totalLpBefore - withdrawablePreview, "withdrawable LP removed"
            );
            assertEq(reclassified.totalFeeLp, feePreview, "reclassified total fee LP");
            assertEq(reclassified.totalWithdrawableLp, withdrawablePreview, "reclassified total withdrawable LP");
            assertEq(reclassified.pairTotalSupply, pairSupplyBefore, "reclassification pair total supply");
            assertGt(reclassified.sqrtKOfLp, 0, "reclassification sqrtK nonzero");
        }
        assertEq(pairSupplyBefore - pair.totalSupply(), 0, "pair LP supply unchanged");
        assertEq(stakeLpBefore - pair.balanceOf(address(stake)), 0, "Stake LP balance unchanged");

        LiquidityStakeAbandonedPayload memory payload =
            abi.decode(_findLog(logs, LIQUIDITY_STAKE_ABANDONED_TOPIC).data, (LiquidityStakeAbandonedPayload));
        assertEq(payload.lpToFeeLp, expectedLpToFee, "fee growth reclassified before member LP share");
        assertEq(payload.totalLiquidityShares, 0, "liquidity shares fully removed");
        assertEq(payload.totalWithdrawableLp, 0, "withdrawable LP converted to fee");
        assertEq(payload.totalFeeLp, feePreview + expectedLpToFee, "fee LP plus converted fee LP");
        assertEq(payload.totalGovPower, 0, "total gov power cleared");
        assertEq(afterState.totalLiquidityShares, 0, "final total liquidity shares");
        assertEq(afterState.withdrawableLp, 0, "final withdrawable LP");
        assertEq(afterState.feeLp, payload.totalFeeLp, "final fee LP");
        assertEq(afterState.totalLp, totalLpBefore, "final total LP accounting");
        assertEq(afterState.pairTotalSupply, pairSupplyBefore, "final pair LP supply");
        assertEq(afterState.pairStakeLp, stakeLpBefore, "final pair Stake LP balance");
    }

    // ============ Abandon history ============

    function _seedHistory() internal returns (HistoryFixture memory fx) {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        _stakeBoost(staker, memberId, 100e18, 3);
        _stakeLiquidity(other, otherMemberId, 30_000e18, 30_000e18, 3);
        _stakeBoost(other, otherMemberId, 200e18, 3);

        fx.roundOne = phase.currentPhase();
        fx.blockOne = block.number;
        vm.prank(staker);
        stake.abandonBoostStake(address(token), memberId);

        phase.setPhase(2);
        vm.roll(block.number + 7);
        fx.roundTwo = phase.currentPhase();
        fx.blockTwo = block.number;

        vm.prank(other);
        stake.abandonBoostStake(address(token), otherMemberId);

        uint256 otherShares;
        (otherShares,,,,,,) = _memberStake(otherMemberId);
        fx.otherShares = otherShares;
        {
            (uint256 totalShares, , uint256 withdrawable, , , , ,) = stake.totalStake(address(token));
            fx.otherLpToFee = otherShares * withdrawable / totalShares;
        }
        vm.prank(other);
        stake.abandonLiquidityStake(address(token), otherMemberId);

        uint256 stakerShares;
        (stakerShares,,,,,,) = _memberStake(memberId);
        fx.stakerShares = stakerShares;
        {
            (uint256 totalShares, , uint256 withdrawable, , , , ,) = stake.totalStake(address(token));
            fx.stakerLpToFee = stakerShares * withdrawable / totalShares;
        }
        vm.prank(staker);
        stake.abandonLiquidityStake(address(token), memberId);
    }

    function testAbandonHistoryBoostRecordsAndPaging() external {
        HistoryFixture memory fx = _seedHistory();
        (BoostStakeAbandonInfo[] memory infos, uint256 total) =
            stake.boostStakeAbandonInfos(address(token), 0, 10, false);
        assertEq(total, 2, "two boost abandon records");
        assertEq(infos.length, 2, "first page has both");
        assertEq(infos[0].round, fx.roundOne, "first boost record round");
        assertEq(infos[0].blockNumber, fx.blockOne, "first boost record block");
        assertEq(infos[0].memberId, memberId, "first boost record member");
        assertEq(infos[0].caller, staker, "first boost record caller");
        assertEq(infos[0].boostSharesBurned, 100e18, "first boost record amount");
        assertEq(infos[1].round, fx.roundTwo, "second boost record round");
        assertEq(infos[1].blockNumber, fx.blockTwo, "second boost record block");
        assertEq(infos[1].memberId, otherMemberId, "second boost record member");
        assertEq(infos[1].caller, other, "second boost record caller");
        assertEq(infos[1].boostSharesBurned, 200e18, "second boost record amount");

        (BoostStakeAbandonInfo[] memory reverseInfos, uint256 reverseTotal) =
            stake.boostStakeAbandonInfos(address(token), 0, 10, true);
        assertEq(reverseTotal, 2, "reverse total");
        assertEq(reverseInfos[0].memberId, otherMemberId, "reverse newest first");
        assertEq(reverseInfos[1].memberId, memberId, "reverse oldest last");

        (BoostStakeAbandonInfo[] memory page, uint256 pageTotal) =
            stake.boostStakeAbandonInfos(address(token), 1, 1, false);
        assertEq(pageTotal, 2, "page total");
        assertEq(page.length, 1, "page length");
        assertEq(page[0].memberId, otherMemberId, "offset skips first record");
        (BoostStakeAbandonInfo[] memory emptyPage, uint256 emptyTotal) =
            stake.boostStakeAbandonInfos(address(token), 5, 10, false);
        assertEq(emptyTotal, 2, "out of range total");
        assertEq(emptyPage.length, 0, "out of range empty");
        (BoostStakeAbandonInfo[] memory zeroLimit, uint256 zeroLimitTotal) =
            stake.boostStakeAbandonInfos(address(token), 0, 0, false);
        assertEq(zeroLimit.length, 0, "limit zero returns empty");
        assertEq(zeroLimitTotal, 2, "limit zero returns total");
    }

    function testAbandonHistoryLiquidityRecords() external {
        HistoryFixture memory fx = _seedHistory();
        (LiquidityStakeAbandonInfo[] memory infos, uint256 total) =
            stake.liquidityStakeAbandonInfos(address(token), 0, 10, false);
        assertEq(total, 2, "two liquidity abandon records");
        assertEq(infos.length, 2, "both liquidity records returned");
        assertEq(infos[0].round, fx.roundTwo, "first liquidity record round");
        assertEq(infos[0].blockNumber, fx.blockTwo, "first liquidity record block");
        assertEq(infos[0].memberId, otherMemberId, "first liquidity record member");
        assertEq(infos[0].caller, other, "first liquidity record caller");
        assertEq(infos[0].liquidityShares, fx.otherShares, "first liquidity record shares");
        assertEq(infos[0].lpToFeeLp, fx.otherLpToFee, "first liquidity record LP");
        assertEq(infos[1].memberId, memberId, "second liquidity record member");
        assertEq(infos[1].liquidityShares, fx.stakerShares, "second liquidity record shares");
        assertEq(infos[1].lpToFeeLp, fx.stakerLpToFee, "second liquidity record LP");
        assertEq(infos[1].round, fx.roundTwo, "second liquidity record round");
        assertEq(infos[1].blockNumber, fx.blockTwo, "second liquidity record block");
        assertEq(infos[1].caller, staker, "second liquidity record caller");

        (LiquidityStakeAbandonInfo[] memory reverseInfos, uint256 reverseTotal) =
            stake.liquidityStakeAbandonInfos(address(token), 0, 10, true);
        assertEq(reverseTotal, 2, "liquidity reverse total");
        assertEq(reverseInfos[0].memberId, memberId, "liquidity reverse newest first");
        assertEq(reverseInfos[1].memberId, otherMemberId, "liquidity reverse oldest last");
    }

    function testAbandonHistoryMemberQueries() external {
        HistoryFixture memory fx = _seedHistory();
        (BoostStakeAbandonInfo[] memory stakerBoostInfos, uint256 stakerBoostTotal) =
            stake.boostStakeAbandonInfosByMemberId(address(token), memberId, 0, 10, false);
        assertEq(stakerBoostTotal, 1, "staker boost history count");
        assertEq(stakerBoostInfos.length, 1, "staker boost history length");
        assertEq(stakerBoostInfos[0].memberId, memberId, "staker boost history member");
        assertEq(stakerBoostInfos[0].boostSharesBurned, 100e18, "staker boost history amount");
        (BoostStakeAbandonInfo[] memory otherBoostInfos, uint256 otherBoostTotal) =
            stake.boostStakeAbandonInfosByMemberId(address(token), otherMemberId, 0, 10, false);
        assertEq(otherBoostTotal, 1, "other boost history count");
        assertEq(otherBoostInfos[0].memberId, otherMemberId, "other boost history member");

        (LiquidityStakeAbandonInfo[] memory stakerLiquidityInfos, uint256 stakerLiquidityTotal) =
            stake.liquidityStakeAbandonInfosByMemberId(address(token), memberId, 0, 10, false);
        assertEq(stakerLiquidityTotal, 1, "staker liquidity history count");
        assertEq(stakerLiquidityInfos[0].lpToFeeLp, fx.stakerLpToFee, "staker liquidity history LP");
        (LiquidityStakeAbandonInfo[] memory otherLiquidityInfos, uint256 otherLiquidityTotal) =
            stake.liquidityStakeAbandonInfosByMemberId(address(token), otherMemberId, 0, 10, false);
        assertEq(otherLiquidityTotal, 1, "other liquidity history count");
        assertEq(otherLiquidityInfos[0].lpToFeeLp, fx.otherLpToFee, "other liquidity history LP");

        (BoostStakeAbandonInfo[] memory missingBoost, uint256 missingBoostTotal) =
            stake.boostStakeAbandonInfosByMemberId(address(token), 999, 0, 10, false);
        assertEq(missingBoostTotal, 0, "missing member boost total");
        assertEq(missingBoost.length, 0, "missing member boost records");
        (LiquidityStakeAbandonInfo[] memory missingLiquidity, uint256 missingLiquidityTotal) =
            stake.liquidityStakeAbandonInfosByMemberId(address(token), 999, 0, 10, true);
        assertEq(missingLiquidityTotal, 0, "missing member liquidity total");
        assertEq(missingLiquidity.length, 0, "missing member liquidity records");

        (BoostStakeAbandonInfo[] memory stakerBoostNone, uint256 stakerBoostNoneTotal) =
            stake.boostStakeAbandonInfosByMemberId(address(token), memberId, 0, 0, false);
        assertEq(stakerBoostNone.length, 0, "member limit zero returns empty");
        assertEq(stakerBoostNoneTotal, 1, "member limit zero still returns total");
    }


    function testAbandonHistoryRecordedOnlyOnSuccessfulCalls() external {
        _stakeLiquidity(staker, memberId, 20_000e18, 20_000e18, 3);
        vm.prank(stranger);
        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.NotMemberOwner.selector, memberId));
        stake.abandonBoostStake(address(token), memberId);

        {
            (BoostStakeAbandonInfo[] memory infos, uint256 total) =
                stake.boostStakeAbandonInfos(address(token), 0, 10, false);
            assertEq(total, 0, "failed call leaves no boost history");
            assertEq(infos.length, 0, "failed call leaves no boost record");
        }

        vm.prank(staker);
        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.NoStakedBoost.selector, address(token), memberId));
        stake.abandonBoostStake(address(token), memberId);

        {
            (BoostStakeAbandonInfo[] memory infos, uint256 total) =
                stake.boostStakeAbandonInfos(address(token), 0, 10, false);
            assertEq(total, 0, "no boost history after no-op failure");
            assertEq(infos.length, 0, "no boost record after no-op failure");
        }

        _stakeBoost(staker, memberId, 100e18, 3);
        LiquiditySnapshot memory before = _snapshotLiquidity(memberId);
        (, uint256 boostSharesBefore,,,,,) = _memberStake(memberId);
        assertEq(boostSharesBefore, 100e18, "boost position exists before failed liquidity abandon");

        vm.prank(staker);
        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.BoostStakeNotCleared.selector, address(token), memberId));
        stake.abandonLiquidityStake(address(token), memberId);

        LiquiditySnapshot memory afterState = _snapshotLiquidity(memberId);
        (, uint256 boostSharesAfter,,,,,) = _memberStake(memberId);
        assertEq(afterState.liquidityShares, before.liquidityShares, "failed liquidity abandon preserves shares");
        assertEq(boostSharesAfter, boostSharesBefore, "failed liquidity abandon preserves boost shares");
        assertEq(
            afterState.totalLiquidityShares,
            before.totalLiquidityShares,
            "failed liquidity abandon preserves total shares"
        );
        assertEq(afterState.totalBoostShares, before.totalBoostShares, "failed liquidity abandon preserves boost total");
        assertEq(afterState.totalLp, before.totalLp, "failed liquidity abandon preserves LP");
        assertEq(afterState.withdrawableLp, before.withdrawableLp, "failed liquidity abandon preserves withdrawable");
        assertEq(afterState.feeLp, before.feeLp, "failed liquidity abandon preserves fee LP");
        assertEq(afterState.govPower, before.govPower, "failed liquidity abandon preserves gov power");
        assertEq(afterState.totalGovPower, before.totalGovPower, "failed liquidity abandon preserves total gov power");
        assertEq(
            afterState.tokenTotalSupply,
            before.tokenTotalSupply,
            "failed liquidity abandon preserves token supply"
        );

        {
            (BoostStakeAbandonInfo[] memory boostInfos, uint256 boostTotal) =
                stake.boostStakeAbandonInfos(address(token), 0, 10, false);
            assertEq(boostTotal, 0, "community boost history unchanged");
            assertEq(boostInfos.length, 0, "no community boost record");
            (LiquidityStakeAbandonInfo[] memory liquidityInfos, uint256 liquidityTotal) =
                stake.liquidityStakeAbandonInfos(address(token), 0, 10, false);
            assertEq(liquidityTotal, 0, "community liquidity history unchanged");
            assertEq(liquidityInfos.length, 0, "no community liquidity record");
        }
        {
            (BoostStakeAbandonInfo[] memory memberBoostInfos, uint256 memberBoostTotal) =
                stake.boostStakeAbandonInfosByMemberId(address(token), memberId, 0, 10, false);
            assertEq(memberBoostTotal, 0, "member boost history unchanged");
            assertEq(memberBoostInfos.length, 0, "no member boost record");
            (LiquidityStakeAbandonInfo[] memory memberLiquidityInfos, uint256 memberLiquidityTotal) =
                stake.liquidityStakeAbandonInfosByMemberId(address(token), memberId, 0, 10, false);
            assertEq(memberLiquidityTotal, 0, "member liquidity history unchanged");
            assertEq(memberLiquidityInfos.length, 0, "no member liquidity record");
        }
    }
}
