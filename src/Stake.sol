// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pagination} from "@libs/Pagination.sol";
import {StakeRoundHistory, StakeRoundHistoryState} from "./StakeRoundHistory.sol";
import {IPhase} from "./interfaces/IPhase.sol";
import {ILaunch} from "./interfaces/ILaunch.sol";
import {ISubmit} from "./interfaces/ISubmit.sol";
import {ILOVE20Token} from "./interfaces/ILOVE20Token.sol";
import {IMemberNFT} from "./interfaces/IMemberNFT.sol";
import {IUniswapV2Pair} from "./interfaces/UniswapV2/IUniswapV2Pair.sol";
import {IUniswapV2Factory} from "./interfaces/UniswapV2/IUniswapV2Factory.sol";
import {IUniswapV2Router02} from "./interfaces/UniswapV2/IUniswapV2Router02.sol";
import {IVote} from "./interfaces/IVote.sol";
import {
    IStake,
    DexConfig,
    MemberStake,
    TotalStake,
    BoostStakeAbandonInfo,
    LiquidityStakeAbandonInfo
} from "./interfaces/IStake.sol";

struct AddedLiquidity {
    uint256 tokenAmount;
    uint256 parentTokenAmount;
    uint256 lpMinted;
    uint256 liquiditySharesAdded;
}

struct MergedStake {
    uint256 liquidityShares;
    uint256 boostShares;
    uint256 prevSourceGovPower;
    uint256 prevSourcePromisedWaitingPhases;
    uint256 targetGovPower;
    uint256 targetLiquidityShares;
    uint256 targetBoostShares;
    uint256 targetPromisedWaitingPhases;
    uint256 totalGovPower;
}

struct PairSnapshot {
    uint256 reserveToken;
    uint256 reserveParent;
    uint256 pairTotalSupply;
    // Load-bearing: Pair mint and burn include the pending protocol-fee LP in their supply.
    uint256 effectiveSupply;
}

struct StakeWrite {
    uint256 round;
    uint256 memberId;
    address memberOwner;
    uint256 promisedWaitingPhases;
    uint256 prevPromisedWaitingPhases;
}

struct LiquidityStakedPayload {
    address tokenAddress;
    uint256 round;
    uint256 memberId;
    address caller;
    address memberOwner;
    uint256 tokenAmount;
    uint256 parentTokenAmount;
    uint256 promisedWaitingPhases;
    uint256 prevPromisedWaitingPhases;
    uint256 govPowerAdded;
    uint256 liquiditySharesAdded;
    uint256 liquidityShares;
    uint256 totalLiquidityShares;
    uint256 totalGovPower;
    uint256 totalWithdrawableLp;
}

struct BoostStakedPayload {
    address tokenAddress;
    uint256 round;
    uint256 memberId;
    address caller;
    address memberOwner;
    uint256 boostAmount;
    uint256 promisedWaitingPhases;
    uint256 prevPromisedWaitingPhases;
    uint256 govPowerAdded;
    uint256 govPower;
    uint256 boostShares;
    uint256 totalBoostShares;
    uint256 totalBoostPower;
    uint256 totalGovPower;
}

struct LiquidityStakeAbandonedPayload {
    address tokenAddress;
    uint256 round;
    uint256 memberId;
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

contract Stake is IStake {
    using StakeRoundHistory for StakeRoundHistoryState;
    using SafeERC20 for IERC20;

    uint256 private constant PRECISION = 1e18;
    uint256 public constant LIQUIDITY_TOKEN_EQUIVALENCE_FACTOR = 2;

    address public PHASE_ADDRESS;
    address public MEMBER_NFT_ADDRESS;
    address public VOTE_ADDRESS;
    address public LAUNCH_ADDRESS;
    address public ROUTER_ADDRESS;
    address public PAIR_FACTORY_ADDRESS;
    uint256 public PROMISED_WAITING_PHASES_MIN;
    uint256 public PROMISED_WAITING_PHASES_MAX;
    uint256 public FEE_SETTLEMENT_RATIO;
    uint256 public BOOST_STAKE_SUPPLY_FACTOR;
    uint256 public BOOST_STAKE_MULTIPLIER;
    uint256 public SWAP_FEE_FOR_LP_RATIO;
    uint256 public SWAP_FEE_FOR_PROTOCOL_RATIO;

    uint256 internal _feeNumerator;
    uint256 internal _feeDenominator;

    // tokenAddress => community token and parent token pair address
    mapping(address => address) internal _pairAddressByTokenAddress;
    // tokenAddress => aggregate community stake state
    mapping(address => TotalStake) internal _totalStake;
    // tokenAddress => memberId => member stake state
    mapping(address => mapping(uint256 => MemberStake)) internal _memberStake;
    // tokenAddress => cumulative community tokens burned during fee settlements
    mapping(address => uint256) internal _totalBurnedToken;
    // tokenAddress => cumulative parent tokens burned during fee settlements
    mapping(address => uint256) internal _totalParentTokenBurned;
    StakeRoundHistoryState internal _roundHistory;
    // tokenAddress => phase of the last realised settlement; one settlement per community per phase
    mapping(address => uint256) internal _lastSettlePhase;
    // tokenAddress => tracked community-token liquidity principal
    mapping(address => uint256) internal _totalLiquidityTokenAmount;
    // tokenAddress => memberId => last round a liquidity or boost addition exceeded existing shares
    mapping(address tokenAddress => mapping(uint256 memberId => uint256)) public lastMajorStakeRound;
    // tokenAddress => append-only boost stake abandonment history
    mapping(address => BoostStakeAbandonInfo[]) internal _boostStakeAbandonInfosByTokenAddress;
    // tokenAddress => append-only liquidity stake abandonment history
    mapping(address => LiquidityStakeAbandonInfo[]) internal _liquidityStakeAbandonInfosByTokenAddress;
    // tokenAddress => memberId => indexes into the community boost stake abandonment history
    mapping(address => mapping(uint256 => uint256[])) internal _boostStakeAbandonInfoIndexesByMemberId;
    // tokenAddress => memberId => indexes into the community liquidity stake abandonment history
    mapping(address => mapping(uint256 => uint256[])) internal _liquidityStakeAbandonInfoIndexesByMemberId;

    // forge-lint: disable-next-item(missing-zero-check)
    constructor(
        address phaseAddress,
        address memberNFTAddress,
        address voteAddress,
        address launchAddress,
        DexConfig memory dexConfig,
        uint256 promisedWaitingPhasesMin,
        uint256 promisedWaitingPhasesMax,
        uint256 feeSettlementRatio,
        uint256 boostStakeSupplyFactor,
        uint256 boostStakeMultiplier
    ) {
        PHASE_ADDRESS = phaseAddress;
        MEMBER_NFT_ADDRESS = memberNFTAddress;
        VOTE_ADDRESS = voteAddress;
        LAUNCH_ADDRESS = launchAddress;
        PROMISED_WAITING_PHASES_MIN = promisedWaitingPhasesMin;
        PROMISED_WAITING_PHASES_MAX = promisedWaitingPhasesMax;
        FEE_SETTLEMENT_RATIO = feeSettlementRatio;
        BOOST_STAKE_SUPPLY_FACTOR = boostStakeSupplyFactor;
        BOOST_STAKE_MULTIPLIER = boostStakeMultiplier;
        _initDexConfig(dexConfig);
    }

    function _initDexConfig(DexConfig memory config) private {
        uint256 swapFeeForLpRatio = config.swapFeeForLpRatio;
        uint256 swapFeeForProtocolRatio = config.swapFeeForProtocolRatio;
        if (swapFeeForLpRatio == 0) revert ZeroLpFeeRatio();
        if (swapFeeForLpRatio <= swapFeeForProtocolRatio) {
            revert ProtocolFeeRatioNotBelowLpRatio(swapFeeForLpRatio, swapFeeForProtocolRatio);
        }
        if (swapFeeForLpRatio + swapFeeForProtocolRatio >= 1e18) {
            revert SwapFeeRatiosConsumeTheWholeAmount(swapFeeForLpRatio, swapFeeForProtocolRatio);
        }

        ROUTER_ADDRESS = config.router;
        PAIR_FACTORY_ADDRESS = config.pairFactory;
        SWAP_FEE_FOR_LP_RATIO = swapFeeForLpRatio;
        SWAP_FEE_FOR_PROTOCOL_RATIO = swapFeeForProtocolRatio;

        uint256 divisor = _gcd(swapFeeForLpRatio, swapFeeForProtocolRatio);
        _feeNumerator = swapFeeForProtocolRatio / divisor;
        _feeDenominator = swapFeeForLpRatio / divisor;
    }

    function _gcd(uint256 a, uint256 b) private pure returns (uint256) {
        while (b != 0) {
            (a, b) = (b, a % b);
        }
        return a;
    }

    function settleFees(address tokenAddress) external {
        _checkToken(tokenAddress);
        _settleFees(tokenAddress, _pairFor(tokenAddress), _currentRound());
    }

    modifier onlyMemberOwner(uint256 memberId) {
        if (IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId) != msg.sender) revert NotMemberOwner(memberId);
        _;
    }

    modifier nonExpired(uint256 deadline) {
        // The caller sets the latest acceptable inclusion time.
        // forge-lint: disable-next-item(block-timestamp)
        if (block.timestamp > deadline) revert DeadlineExpired(deadline);
        _;
    }

    function stakeLiquidity(
        address tokenAddress,
        uint256 tokenAmount,
        uint256 parentTokenAmount,
        uint256 promisedWaitingPhases,
        uint256 memberId,
        uint256 deadline
    ) external nonExpired(deadline) returns (uint256 govPowerAdded, uint256 liquiditySharesAdded) {
        return _stakeLiquidity(tokenAddress, tokenAmount, parentTokenAmount, promisedWaitingPhases, memberId);
    }

    function _stakeLiquidity(
        address tokenAddress,
        uint256 tokenAmount,
        uint256 parentTokenAmount,
        uint256 promisedWaitingPhases,
        uint256 memberId
    ) private returns (uint256 govPowerAdded, uint256 liquiditySharesAdded) {
        if (tokenAmount == 0) revert ZeroTokenAmount();
        if (parentTokenAmount == 0) revert ZeroParentTokenAmount();
        _checkPromisedWaitingPhases(promisedWaitingPhases);
        address memberOwner = IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId);
        _checkToken(tokenAddress);
        address pair = _pairFor(tokenAddress);
        uint256 round = _checkActiveRound();

        MemberStake storage member = _memberStake[tokenAddress][memberId];
        _checkNoUnstakeRequest(member, tokenAddress, memberId);
        _checkPromisedWaitingPhasesNotRewritten(tokenAddress, memberId, member, memberOwner, promisedWaitingPhases);

        AddedLiquidity memory added = _addLiquidity(tokenAddress, pair, round, tokenAmount, parentTokenAmount);
        StakeWrite memory write = StakeWrite({
            round: round,
            memberId: memberId,
            memberOwner: memberOwner,
            promisedWaitingPhases: promisedWaitingPhases,
            prevPromisedWaitingPhases: member.promisedWaitingPhases
        });
        return _creditLiquidity(tokenAddress, pair, write, added);
    }

    function stakeBoost(address tokenAddress, uint256 boostAmount, uint256 promisedWaitingPhases, uint256 memberId, uint256 deadline)
        external
        nonExpired(deadline)
        returns (uint256 govPowerAdded)
    {
        return _stakeBoost(tokenAddress, boostAmount, promisedWaitingPhases, memberId);
    }

    function _stakeBoost(address tokenAddress, uint256 boostAmount, uint256 promisedWaitingPhases, uint256 memberId)
        private returns (uint256 govPowerAdded)
    {
        if (boostAmount == 0) revert ZeroBoostAmount();
        _checkPromisedWaitingPhases(promisedWaitingPhases);
        address memberOwner = IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId);
        _checkToken(tokenAddress);
        uint256 round = _checkActiveRound();

        MemberStake storage member = _memberStake[tokenAddress][memberId];
        _checkNoUnstakeRequest(member, tokenAddress, memberId);
        _checkStakedLiquidity(member, tokenAddress, memberId);
        _checkPromisedWaitingPhasesNotRewritten(tokenAddress, memberId, member, memberOwner, promisedWaitingPhases);

        TotalStake storage totals = _totalStake[tokenAddress];
        _checkBoostCap(tokenAddress, round, memberId, boostAmount);

        StakeWrite memory write = StakeWrite({
            round: round,
            memberId: memberId,
            memberOwner: memberOwner,
            promisedWaitingPhases: promisedWaitingPhases,
            prevPromisedWaitingPhases: member.promisedWaitingPhases
        });

        IERC20(tokenAddress).safeTransferFrom(msg.sender, address(this), boostAmount);

        if (boostAmount > member.boostShares) lastMajorStakeRound[tokenAddress][memberId] = round;
        member.boostShares += boostAmount;
        totals.totalBoostShares += boostAmount;

        if (promisedWaitingPhases > write.prevPromisedWaitingPhases) {
            govPowerAdded = member.liquidityShares * (promisedWaitingPhases - write.prevPromisedWaitingPhases);
            member.promisedWaitingPhases = promisedWaitingPhases;
            _roundHistory.addGovPower(tokenAddress, round, memberId, govPowerAdded);
        }

        _roundHistory.addBoostShares(tokenAddress, round, memberId, boostAmount);

        _emitBoostStaked(_boostStakedPayload(tokenAddress, write, boostAmount, govPowerAdded));
    }

    function increasePromisedWaitingPhases(
        address tokenAddress,
        uint256 memberId,
        uint256 promisedWaitingPhases
    ) external onlyMemberOwner(memberId) returns (uint256 govPowerAdded) {
        _checkToken(tokenAddress);
        _checkPromisedWaitingPhases(promisedWaitingPhases);
        MemberStake storage member = _memberStake[tokenAddress][memberId];
        _checkNoUnstakeRequest(member, tokenAddress, memberId);
        _checkStakedLiquidity(member, tokenAddress, memberId);
        uint256 previous = member.promisedWaitingPhases;
        if (promisedWaitingPhases < previous) revert PromisedWaitingPhasesDecreased(promisedWaitingPhases, previous);
        uint256 round = _checkActiveRound();
        govPowerAdded = member.liquidityShares * (promisedWaitingPhases - previous);
        member.promisedWaitingPhases = promisedWaitingPhases;
        _roundHistory.addGovPower(tokenAddress, round, memberId, govPowerAdded);
        emit PromisedWaitingPhasesIncreased({
            tokenAddress: tokenAddress,
            memberId: memberId,
            round: round,
            previous: previous,
            promisedWaitingPhases: promisedWaitingPhases,
            govPowerAdded: govPowerAdded
        });
    }

    function unstake(address tokenAddress, uint256 memberId) external onlyMemberOwner(memberId) {
        _checkToken(tokenAddress);

        MemberStake storage member = _memberStake[tokenAddress][memberId];
        _checkNoUnstakeRequest(member, tokenAddress, memberId);
        _checkStakedLiquidity(member, tokenAddress, memberId);

        uint256 round = _currentRound();
        if (_hasUsedGovPower(tokenAddress, round, memberId)) {
            revert GovPowerUsed(tokenAddress, round, memberId);
        }

        uint256 govPowerRemoved = _govPowerOf(member);
        uint256 boostShares = member.boostShares;

        member.unlockRequestPhase = round;
        _roundHistory.recordUnlock(tokenAddress, round, memberId, govPowerRemoved, boostShares);

        uint256 boostPowerTotal = _roundHistory.totalBoostPower(tokenAddress, round);
        uint256 totalGovPowerAfter = _roundHistory.totalGovPower(tokenAddress, round);

        emit Unstaked({
            tokenAddress: tokenAddress,
            round: round,
            memberId: memberId,
            promisedWaitingPhases: member.promisedWaitingPhases,
            govPowerRemoved: govPowerRemoved,
            liquidityShares: member.liquidityShares,
            boostShares: member.boostShares,
            totalBoostPower: boostPowerTotal,
            totalGovPower: totalGovPowerAfter
        });
    }

    function withdraw(address tokenAddress, uint256 memberId, uint256 deadline) external nonExpired(deadline) onlyMemberOwner(memberId) {
        _withdraw(tokenAddress, memberId);
    }

    function _withdraw(address tokenAddress, uint256 memberId) private {
        _checkToken(tokenAddress);
        address pair = _pairFor(tokenAddress);

        MemberStake storage member = _memberStake[tokenAddress][memberId];
        if (member.unlockRequestPhase == 0) revert UnstakeNotRequested(tokenAddress, memberId);
        _checkStakedLiquidity(member, tokenAddress, memberId);

        uint256 round = _currentRound();
        uint256 promisedWaitingPhases = member.promisedWaitingPhases;
        uint256 liquidityShares = member.liquidityShares;
        uint256 boostShares = member.boostShares;
        if (round <= member.unlockRequestPhase + promisedWaitingPhases) {
            revert UnlockRoundNotReached(round, member.unlockRequestPhase + promisedWaitingPhases);
        }

        delete _memberStake[tokenAddress][memberId];
        delete lastMajorStakeRound[tokenAddress][memberId];

        (
            uint256 tokenAmountForLiquidity,
            uint256 parentTokenAmountForLiquidity,
            uint256 withdrawableLpBurned,
            uint256 withdrawableLpToMember
        ) = _withdrawLiquidity(tokenAddress, pair, round, liquidityShares);

        // Only the asset and the community share total move here: the boost history was already reduced
        // when the unlock was requested.
        if (boostShares > 0) {
            IERC20(tokenAddress).safeTransfer(msg.sender, boostShares);
            _totalStake[tokenAddress].totalBoostShares -= boostShares;
        }

        TotalStake storage totals = _totalStake[tokenAddress];
        // forge-lint: disable-next-item(reentrancy-events)
        emit StakeWithdrawn({
            tokenAddress: tokenAddress,
            round: round,
            memberId: memberId,
            promisedWaitingPhases: promisedWaitingPhases,
            liquidityShares: liquidityShares,
            tokenAmountForLiquidity: tokenAmountForLiquidity,
            parentTokenAmountForLiquidity: parentTokenAmountForLiquidity,
            boostShares: boostShares,
            withdrawableLpBurned: withdrawableLpBurned,
            withdrawableLpToMember: withdrawableLpToMember,
            totalLiquidityShares: totals.totalLiquidityShares,
            totalBoostShares: totals.totalBoostShares,
            totalWithdrawableLp: totals.lastWithdrawableLp
        });
    }

    function abandonBoostStake(address tokenAddress, uint256 memberId) external onlyMemberOwner(memberId) {
        _checkToken(tokenAddress);
        MemberStake storage member = _memberStake[tokenAddress][memberId];
        _checkNoUnstakeRequest(member, tokenAddress, memberId);
        uint256 boostShares = member.boostShares;
        if (boostShares == 0) revert NoStakedBoost(tokenAddress, memberId);

        uint256 round = _currentRound();

        member.boostShares = 0;
        TotalStake storage totals = _totalStake[tokenAddress];
        totals.totalBoostShares -= boostShares;
        _roundHistory.recordBoostAbandon(tokenAddress, round, memberId, boostShares);

        uint256 boostStakeAbandonInfoIndex = _boostStakeAbandonInfosByTokenAddress[tokenAddress].length;
        _boostStakeAbandonInfosByTokenAddress[tokenAddress].push(
            BoostStakeAbandonInfo({
                round: round,
                blockNumber: block.number,
                memberId: memberId,
                caller: msg.sender,
                boostSharesBurned: boostShares
            })
        );
        _boostStakeAbandonInfoIndexesByMemberId[tokenAddress][memberId].push(boostStakeAbandonInfoIndex);

        ILOVE20Token(tokenAddress).burn(boostShares);

        // forge-lint: disable-next-item(reentrancy-events)
        emit BoostStakeAbandoned({
            tokenAddress: tokenAddress,
            round: round,
            memberId: memberId,
            caller: msg.sender,
            boostSharesBurned: boostShares,
            totalBoostShares: totals.totalBoostShares,
            totalBoostPower: _roundHistory.totalBoostPower(tokenAddress, round)
        });
    }

    function abandonLiquidityStake(address tokenAddress, uint256 memberId) external onlyMemberOwner(memberId) {
        _checkToken(tokenAddress);
        address pair = _pairFor(tokenAddress);
        MemberStake storage member = _memberStake[tokenAddress][memberId];
        _checkNoUnstakeRequest(member, tokenAddress, memberId);
        _checkStakedLiquidity(member, tokenAddress, memberId);
        if (member.boostShares != 0) revert BoostStakeNotCleared(tokenAddress, memberId);

        uint256 round = _currentRound();

        uint256 promisedWaitingPhases = member.promisedWaitingPhases;
        uint256 liquidityShares = member.liquidityShares;
        uint256 govPowerRemoved = _govPowerOf(member);

        delete _memberStake[tokenAddress][memberId];
        delete lastMajorStakeRound[tokenAddress][memberId];
        _roundHistory.recordUnlock(tokenAddress, round, memberId, govPowerRemoved, 0);

        _settleFees(tokenAddress, pair, round);

        TotalStake storage totals = _totalStake[tokenAddress];
        uint256 lpToFeeLp =
            _withdrawableLpForShares(liquidityShares, totals.lastWithdrawableLp, totals.totalLiquidityShares);
        totals.lastWithdrawableLp -= lpToFeeLp;
        totals.lastFeeLp += lpToFeeLp;

        uint256 liquidityPrincipal = _totalLiquidityTokenAmount[tokenAddress];
        _totalLiquidityTokenAmount[tokenAddress] =
            liquidityPrincipal - (liquidityShares * liquidityPrincipal) / totals.totalLiquidityShares;
        totals.totalLiquidityShares -= liquidityShares;

        uint256 liquidityStakeAbandonInfoIndex = _liquidityStakeAbandonInfosByTokenAddress[tokenAddress].length;
        _liquidityStakeAbandonInfosByTokenAddress[tokenAddress].push(
            LiquidityStakeAbandonInfo({
                round: round,
                blockNumber: block.number,
                memberId: memberId,
                caller: msg.sender,
                liquidityShares: liquidityShares,
                lpToFeeLp: lpToFeeLp
            })
        );
        _liquidityStakeAbandonInfoIndexesByMemberId[tokenAddress][memberId].push(liquidityStakeAbandonInfoIndex);

        _emitLiquidityStakeAbandoned(
            _liquidityStakeAbandonedPayload(
                tokenAddress,
                round,
                memberId,
                msg.sender,
                promisedWaitingPhases,
                liquidityShares,
                lpToFeeLp,
                govPowerRemoved
            )
        );
    }

    function mergeStake(address tokenAddress, uint256 sourceMemberId, uint256 targetMemberId)
        external
        onlyMemberOwner(sourceMemberId)
    {
        if (sourceMemberId == targetMemberId) {
            revert SourceEqualsTarget(sourceMemberId);
        }
        _checkToken(tokenAddress);
        // forge-lint: disable-next-item(unused-return)
        IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(targetMemberId);

        MemberStake storage source = _memberStake[tokenAddress][sourceMemberId];
        MemberStake storage target = _memberStake[tokenAddress][targetMemberId];
        _checkNoUnstakeRequest(source, tokenAddress, sourceMemberId);
        _checkNoUnstakeRequest(target, tokenAddress, targetMemberId);
        _checkStakedLiquidity(source, tokenAddress, sourceMemberId);

        uint256 round = _currentRound();
        if (_hasUsedGovPower(tokenAddress, round, sourceMemberId)) {
            revert GovPowerUsed(tokenAddress, round, sourceMemberId);
        }

        uint256 mergeAfter = lastMajorStakeRound[tokenAddress][sourceMemberId] + source.promisedWaitingPhases;
        if (round <= mergeAfter) revert MergeWaitingPeriodNotElapsed(round, mergeAfter);

        MergedStake memory merged = _mergeIntoTarget(tokenAddress, round, sourceMemberId, targetMemberId);

        emit StakesMerged({
            tokenAddress: tokenAddress,
            round: round,
            sourceMemberId: sourceMemberId,
            targetMemberId: targetMemberId,
            liquiditySharesMerged: merged.liquidityShares,
            boostSharesMerged: merged.boostShares,
            targetGovPower: merged.targetGovPower,
            targetLiquidityShares: merged.targetLiquidityShares,
            targetBoostShares: merged.targetBoostShares,
            targetPromisedWaitingPhases: merged.targetPromisedWaitingPhases,
            prevSourceGovPower: merged.prevSourceGovPower,
            prevSourcePromisedWaitingPhases: merged.prevSourcePromisedWaitingPhases,
            totalGovPower: merged.totalGovPower
        });
    }

    function pairAddress(address tokenAddress) external view returns (address) {
        return _pairAddressByTokenAddress[tokenAddress];
    }

    function totalBurnedToken(address tokenAddress) external view returns (uint256) {
        return _totalBurnedToken[tokenAddress];
    }

    function totalParentTokenBurned(address tokenAddress) external view returns (uint256) {
        return _totalParentTokenBurned[tokenAddress];
    }

    function govPower(
        address tokenAddress,
        uint256 round,
        uint256 memberId
    ) external view returns (uint256 memberGovPower) {
        _checkRoundStarted(round);
        return _roundHistory.govPower(tokenAddress, round, memberId);
    }

    function totalGovPower(
        address tokenAddress,
        uint256 round
    ) external view returns (uint256 communityGovPower) {
        _checkRoundStarted(round);
        return _roundHistory.totalGovPower(tokenAddress, round);
    }

    function totalGovPowerAdded(
        address tokenAddress,
        uint256 round
    ) external view returns (uint256 govPowerAdded) {
        _checkRoundStarted(round);
        return _roundHistory.totalGovPowerAdded(tokenAddress, round);
    }

    function totalGovPowerRemoved(
        address tokenAddress,
        uint256 round
    ) external view returns (uint256 govPowerRemoved) {
        _checkRoundStarted(round);
        return _roundHistory.totalGovPowerRemoved(tokenAddress, round);
    }

    function memberStake(address tokenAddress, uint256 memberId)
        external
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
        MemberStake storage member = _memberStake[tokenAddress][memberId];
        liquidityShares = member.liquidityShares;
        boostShares = member.boostShares;
        promisedWaitingPhases = member.promisedWaitingPhases;
        unlockRequestPhase = member.unlockRequestPhase;
        firstGovPowerRound = member.firstGovPowerRound;

        TotalStake storage totals = _totalStake[tokenAddress];
        address pair = _pairAddressByTokenAddress[tokenAddress];
        if (pair != address(0) && totals.totalLiquidityShares != 0) {
            PairSnapshot memory snapshot = _pairSnapshot(pair, tokenAddress);
            (, uint256 withdrawableLp, ) = _previewReclassification(totals, snapshot);
            uint256 lpAmount = _withdrawableLpForShares(liquidityShares, withdrawableLp, totals.totalLiquidityShares);
            (tokenAmountForLiquidity, parentTokenAmountForLiquidity) = _tokenAmountsForLp(snapshot, lpAmount);
        }
    }

    function totalStake(address tokenAddress)
        external
        view
        returns (
            uint256 totalLiquidityShares,
            uint256 totalLp,
            uint256 withdrawableLp,
            uint256 feeLp,
            uint256 totalBoostShares,
            uint256 tokenAmountForLiquidity,
            uint256 parentTokenAmountForLiquidity,
            uint256 firstGovPowerRound
        )
    {
        TotalStake storage totals = _totalStake[tokenAddress];
        totalLiquidityShares = totals.totalLiquidityShares;
        totalLp = totals.lastFeeLp + totals.lastWithdrawableLp;
        totalBoostShares = totals.totalBoostShares;
        firstGovPowerRound = totals.firstGovPowerRound;

        address pair = _pairAddressByTokenAddress[tokenAddress];
        if (pair == address(0)) {
            return (totalLiquidityShares, totalLp, 0, 0, totalBoostShares, 0, 0, firstGovPowerRound);
        }

        PairSnapshot memory snapshot = _pairSnapshot(pair, tokenAddress);
        (feeLp, withdrawableLp, ) = _previewReclassification(totals, snapshot);
        (tokenAmountForLiquidity, parentTokenAmountForLiquidity) = _tokenAmountsForLp(snapshot, withdrawableLp);
    }

    function liquidityTokenAmount(address tokenAddress) external view returns (uint256) {
        return _totalLiquidityTokenAmount[tokenAddress];
    }

    function boostStakeCap(address tokenAddress, uint256 memberId)
        external
        view
        returns (uint256 memberCap, uint256 memberUsed)
    {
        (, memberCap) = _boostStakeBaseAndMemberCap(tokenAddress, _currentRound(), memberId);
        memberUsed = _memberStake[tokenAddress][memberId].boostShares;
    }

    function canWithdraw(address tokenAddress, uint256 memberId) external view returns (bool) {
        MemberStake storage member = _memberStake[tokenAddress][memberId];
        if (member.unlockRequestPhase == 0) return false;
        return _currentRound() > member.unlockRequestPhase + member.promisedWaitingPhases;
    }

    function boostPower(address tokenAddress, uint256 round, uint256 memberId)
        external
        view
        returns (uint256)
    {
        _checkRoundStarted(round);
        return _roundHistory.boostPower(tokenAddress, round, memberId);
    }

    function totalBoostPower(address tokenAddress, uint256 round) external view returns (uint256) {
        _checkRoundStarted(round);
        return _roundHistory.totalBoostPower(tokenAddress, round);
    }

    function totalBoostPowerAdded(address tokenAddress, uint256 round) external view returns (uint256) {
        _checkRoundStarted(round);
        return _roundHistory.totalBoostPowerAdded(tokenAddress, round);
    }

    function totalBoostPowerRemoved(address tokenAddress, uint256 round) external view returns (uint256) {
        _checkRoundStarted(round);
        return _roundHistory.totalBoostPowerRemoved(tokenAddress, round);
    }

    function boostStakeAbandonInfos(
        address tokenAddress,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (BoostStakeAbandonInfo[] memory boostStakeAbandonInfoList, uint256 totalCount) {
        BoostStakeAbandonInfo[] storage infos = _boostStakeAbandonInfosByTokenAddress[tokenAddress];
        totalCount = infos.length;
        uint256[] memory indices = Pagination.paginateIndices(totalCount, offset, limit, reverse);
        boostStakeAbandonInfoList = new BoostStakeAbandonInfo[](indices.length);
        for (uint256 i = 0; i < indices.length; i++) {
            boostStakeAbandonInfoList[i] = infos[indices[i]];
        }
    }

    function boostStakeAbandonInfosByMemberId(
        address tokenAddress,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (BoostStakeAbandonInfo[] memory boostStakeAbandonInfoList, uint256 totalCount) {
        uint256[] storage infoIndexes = _boostStakeAbandonInfoIndexesByMemberId[tokenAddress][memberId];
        totalCount = infoIndexes.length;
        uint256[] memory pageIndexes = Pagination.paginateIndices(totalCount, offset, limit, reverse);
        BoostStakeAbandonInfo[] storage infos = _boostStakeAbandonInfosByTokenAddress[tokenAddress];
        boostStakeAbandonInfoList = new BoostStakeAbandonInfo[](pageIndexes.length);
        for (uint256 i = 0; i < pageIndexes.length; i++) {
            boostStakeAbandonInfoList[i] = infos[infoIndexes[pageIndexes[i]]];
        }
    }

    function liquidityStakeAbandonInfos(
        address tokenAddress,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (LiquidityStakeAbandonInfo[] memory liquidityStakeAbandonInfoList, uint256 totalCount) {
        LiquidityStakeAbandonInfo[] storage infos = _liquidityStakeAbandonInfosByTokenAddress[tokenAddress];
        totalCount = infos.length;
        uint256[] memory indices = Pagination.paginateIndices(totalCount, offset, limit, reverse);
        liquidityStakeAbandonInfoList = new LiquidityStakeAbandonInfo[](indices.length);
        for (uint256 i = 0; i < indices.length; i++) {
            liquidityStakeAbandonInfoList[i] = infos[indices[i]];
        }
    }

    function liquidityStakeAbandonInfosByMemberId(
        address tokenAddress,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (LiquidityStakeAbandonInfo[] memory liquidityStakeAbandonInfoList, uint256 totalCount) {
        uint256[] storage infoIndexes = _liquidityStakeAbandonInfoIndexesByMemberId[tokenAddress][memberId];
        totalCount = infoIndexes.length;
        uint256[] memory pageIndexes = Pagination.paginateIndices(totalCount, offset, limit, reverse);
        LiquidityStakeAbandonInfo[] storage infos = _liquidityStakeAbandonInfosByTokenAddress[tokenAddress];
        liquidityStakeAbandonInfoList = new LiquidityStakeAbandonInfo[](pageIndexes.length);
        for (uint256 i = 0; i < pageIndexes.length; i++) {
            liquidityStakeAbandonInfoList[i] = infos[infoIndexes[pageIndexes[i]]];
        }
    }

    function _currentRound() private view returns (uint256) {
        return IPhase(PHASE_ADDRESS).currentPhase();
    }

    function _checkRoundStarted(uint256 round) private view {
        uint256 currentRound = _currentRound();
        if (round > currentRound) revert RoundNotStarted(round, currentRound);
    }

    function _boostStakeBaseAndMemberCap(
        address tokenAddress,
        uint256 round,
        uint256 memberId
    )
        private
        view
        returns (uint256 baseCap, uint256 memberCap)
    {
        uint256 liquidityPrincipal = _totalLiquidityTokenAmount[tokenAddress];
        if (liquidityPrincipal == 0) return (0, 0);

        {
            ILOVE20Token token = ILOVE20Token(tokenAddress);
            uint256 maxSupply = token.MAX_SUPPLY();
            if (maxSupply == 0) return (0, 0);
            uint256 mintedShare = Math.mulDiv(liquidityPrincipal, token.totalSupply(), maxSupply);
            baseCap = mintedShare * LIQUIDITY_TOKEN_EQUIVALENCE_FACTOR * BOOST_STAKE_SUPPLY_FACTOR;
        }

        uint256 totalGovPowerAtRound = _roundHistory.totalGovPower(tokenAddress, round);
        if (totalGovPowerAtRound == 0) return (baseCap, 0);

        uint256 memberGovPower = _roundHistory.govPower(tokenAddress, round, memberId);
        memberCap = Math.mulDiv(baseCap, memberGovPower, totalGovPowerAtRound) * BOOST_STAKE_MULTIPLIER;
    }

    function _checkBoostCap(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256 boostAmount
    ) private view {
        MemberStake storage member = _memberStake[tokenAddress][memberId];
        (, uint256 memberCap) = _boostStakeBaseAndMemberCap(tokenAddress, round, memberId);
        if (member.boostShares + boostAmount > memberCap) {
            uint256 memberRemaining = member.boostShares < memberCap ? memberCap - member.boostShares : 0;
            revert BoostCapExceeded(tokenAddress, memberId, boostAmount, memberRemaining);
        }
    }

    function _checkActiveRound() private view returns (uint256 round) {
        round = _currentRound();
        if (round == 0) revert StakeNotStarted();
    }

    function _checkPromisedWaitingPhases(uint256 promisedWaitingPhases) private view {
        if (promisedWaitingPhases < PROMISED_WAITING_PHASES_MIN || promisedWaitingPhases > PROMISED_WAITING_PHASES_MAX) {
            revert InvalidPromisedWaitingPhases(
                promisedWaitingPhases, PROMISED_WAITING_PHASES_MIN, PROMISED_WAITING_PHASES_MAX
            );
        }
    }

    function _checkToken(address tokenAddress) private view {
        if (!ILaunch(LAUNCH_ADDRESS).isLOVE20Token(tokenAddress)) revert TokenNotRegistered(tokenAddress);
    }

    function _checkNoUnstakeRequest(
        MemberStake storage member,
        address tokenAddress,
        uint256 memberId
    ) private view {
        if (member.unlockRequestPhase != 0) revert UnstakeAlreadyRequested(tokenAddress, memberId);
    }

    function _checkStakedLiquidity(
        MemberStake storage member,
        address tokenAddress,
        uint256 memberId
    ) private view {
        if (member.liquidityShares == 0) revert NoStakedLiquidity(tokenAddress, memberId);
    }

    function _checkPromisedWaitingPhasesNotRewritten(
        address tokenAddress,
        uint256 memberId,
        MemberStake storage member,
        address memberOwner,
        uint256 promisedWaitingPhases
    ) private view {
        uint256 current = member.promisedWaitingPhases;
        if (memberOwner != msg.sender && current != 0 && promisedWaitingPhases != current) {
            revert PromisedWaitingPhasesRewritten(tokenAddress, memberId, promisedWaitingPhases, current);
        }
        if (promisedWaitingPhases < current) {
            revert PromisedWaitingPhasesDecreased(promisedWaitingPhases, current);
        }
    }

    function _hasUsedGovPower(
        address tokenAddress,
        uint256 round,
        uint256 memberId
    ) private view returns (bool) {
        if (IVote(VOTE_ADDRESS).voteAmountByMemberId(tokenAddress, round, memberId) != 0) return true;
        return ISubmit(IVote(VOTE_ADDRESS).SUBMIT_ADDRESS()).proposalIdBySubmitterId(tokenAddress, round, memberId) != 0;
    }

    function _pairFor(address tokenAddress) private returns (address pair) {
        pair = _pairAddressByTokenAddress[tokenAddress];
        if (pair == address(0)) {
            pair = IUniswapV2Factory(PAIR_FACTORY_ADDRESS).getPair(
                tokenAddress, ILOVE20Token(tokenAddress).PARENT_TOKEN_ADDRESS()
            );
            if (pair == address(0)) revert PairMissing(tokenAddress);
            _pairAddressByTokenAddress[tokenAddress] = pair;
        }
    }

    function _mergeIntoTarget(
        address tokenAddress,
        uint256 round,
        uint256 sourceMemberId,
        uint256 targetMemberId
    ) private returns (MergedStake memory merged) {
        MemberStake storage source = _memberStake[tokenAddress][sourceMemberId];
        MemberStake storage target = _memberStake[tokenAddress][targetMemberId];
        bool targetIsEmpty = target.liquidityShares == 0 && target.boostShares == 0;

        if (!targetIsEmpty && target.promisedWaitingPhases < source.promisedWaitingPhases) {
            revert TargetPromisedWaitingPhasesTooShort(
                target.promisedWaitingPhases, source.promisedWaitingPhases
            );
        }

        merged.liquidityShares = source.liquidityShares;
        merged.boostShares = source.boostShares;
        merged.prevSourcePromisedWaitingPhases = source.promisedWaitingPhases;
        merged.prevSourceGovPower = _govPowerOf(source);
        uint256 govPowerBefore = _govPowerOf(target);

        if (merged.liquidityShares > target.liquidityShares || merged.boostShares > target.boostShares) {
            lastMajorStakeRound[tokenAddress][targetMemberId] = round;
        }
        target.liquidityShares += merged.liquidityShares;
        target.boostShares += merged.boostShares;
        if (targetIsEmpty) {
            target.promisedWaitingPhases = merged.prevSourcePromisedWaitingPhases;
        }
        if (target.firstGovPowerRound == 0) target.firstGovPowerRound = round;

        merged.targetGovPower = _govPowerOf(target);
        _roundHistory.recordMerge({
            tokenAddress: tokenAddress,
            round: round,
            sourceMemberId: sourceMemberId,
            targetMemberId: targetMemberId,
            prevSourceGovPower: merged.prevSourceGovPower,
            targetGovPowerAdded: merged.targetGovPower - govPowerBefore,
            boostSharesMerged: merged.boostShares
        });
        merged.targetLiquidityShares = target.liquidityShares;
        merged.targetBoostShares = target.boostShares;
        merged.targetPromisedWaitingPhases = target.promisedWaitingPhases;
        merged.totalGovPower = _roundHistory.totalGovPower(tokenAddress, round);

        delete _memberStake[tokenAddress][sourceMemberId];
        delete lastMajorStakeRound[tokenAddress][sourceMemberId];
    }

    function _creditLiquidity(
        address tokenAddress,
        address pair,
        StakeWrite memory write,
        AddedLiquidity memory added
    ) private returns (uint256 govPowerAdded, uint256 liquiditySharesAdded) {
        MemberStake storage member = _memberStake[tokenAddress][write.memberId];
        TotalStake storage totals = _totalStake[tokenAddress];

        liquiditySharesAdded = added.liquiditySharesAdded;
        govPowerAdded = (member.liquidityShares + liquiditySharesAdded) * write.promisedWaitingPhases
            - _govPowerOf(member);

        if (member.firstGovPowerRound == 0 && liquiditySharesAdded != 0) member.firstGovPowerRound = write.round;
        if (totals.firstGovPowerRound == 0 && liquiditySharesAdded != 0) totals.firstGovPowerRound = write.round;

        if (liquiditySharesAdded > member.liquidityShares) lastMajorStakeRound[tokenAddress][write.memberId] = write.round;
        member.liquidityShares += liquiditySharesAdded;
        member.promisedWaitingPhases = write.promisedWaitingPhases;
        totals.totalLiquidityShares += liquiditySharesAdded;
        totals.lastWithdrawableLp += added.lpMinted;
        _totalLiquidityTokenAmount[tokenAddress] += added.tokenAmount;
        _roundHistory.addGovPower(tokenAddress, write.round, write.memberId, govPowerAdded);

        _updateSqrtKBaseline(totals, _pairSnapshot(pair, tokenAddress));

        _emitLiquidityStaked(_liquidityStakedPayload(tokenAddress, write, added, govPowerAdded));
    }

    function _liquidityStakedPayload(
        address tokenAddress,
        StakeWrite memory write,
        AddedLiquidity memory added,
        uint256 govPowerAdded
    ) private view returns (LiquidityStakedPayload memory payload) {
        MemberStake storage member = _memberStake[tokenAddress][write.memberId];
        TotalStake storage totals = _totalStake[tokenAddress];

        payload.tokenAddress = tokenAddress;
        payload.round = write.round;
        payload.memberId = write.memberId;
        payload.caller = msg.sender;
        payload.memberOwner = write.memberOwner;
        payload.tokenAmount = added.tokenAmount;
        payload.parentTokenAmount = added.parentTokenAmount;
        payload.promisedWaitingPhases = write.promisedWaitingPhases;
        payload.prevPromisedWaitingPhases = write.prevPromisedWaitingPhases;
        payload.govPowerAdded = govPowerAdded;
        payload.liquiditySharesAdded = added.liquiditySharesAdded;
        payload.liquidityShares = member.liquidityShares;
        payload.totalLiquidityShares = totals.totalLiquidityShares;
        payload.totalGovPower = _roundHistory.totalGovPower(tokenAddress, write.round);
        payload.totalWithdrawableLp = totals.lastWithdrawableLp;
    }

    function _emitLiquidityStaked(LiquidityStakedPayload memory payload) private {
        // forge-lint: disable-next-item(reentrancy-events)
        emit LiquidityStaked({
            tokenAddress: payload.tokenAddress,
            round: payload.round,
            memberId: payload.memberId,
            caller: payload.caller,
            memberOwner: payload.memberOwner,
            tokenAmount: payload.tokenAmount,
            parentTokenAmount: payload.parentTokenAmount,
            promisedWaitingPhases: payload.promisedWaitingPhases,
            prevPromisedWaitingPhases: payload.prevPromisedWaitingPhases,
            govPowerAdded: payload.govPowerAdded,
            liquiditySharesAdded: payload.liquiditySharesAdded,
            liquidityShares: payload.liquidityShares,
            totalLiquidityShares: payload.totalLiquidityShares,
            totalGovPower: payload.totalGovPower,
            totalWithdrawableLp: payload.totalWithdrawableLp
        });
    }

    function _boostStakedPayload(
        address tokenAddress,
        StakeWrite memory write,
        uint256 boostAmount,
        uint256 govPowerAdded
    ) private view returns (BoostStakedPayload memory payload) {
        MemberStake storage member = _memberStake[tokenAddress][write.memberId];
        TotalStake storage totals = _totalStake[tokenAddress];

        payload.tokenAddress = tokenAddress;
        payload.round = write.round;
        payload.memberId = write.memberId;
        payload.caller = msg.sender;
        payload.memberOwner = write.memberOwner;
        payload.boostAmount = boostAmount;
        payload.promisedWaitingPhases = write.promisedWaitingPhases;
        payload.prevPromisedWaitingPhases = write.prevPromisedWaitingPhases;
        payload.govPowerAdded = govPowerAdded;
        payload.govPower = _govPowerOf(member);
        payload.boostShares = member.boostShares;
        payload.totalBoostShares = totals.totalBoostShares;
        payload.totalBoostPower = _roundHistory.totalBoostPower(tokenAddress, write.round);
        payload.totalGovPower = _roundHistory.totalGovPower(tokenAddress, write.round);
    }

    function _emitBoostStaked(BoostStakedPayload memory payload) private {
        // forge-lint: disable-next-item(reentrancy-events)
        emit BoostStaked({
            tokenAddress: payload.tokenAddress,
            round: payload.round,
            memberId: payload.memberId,
            caller: payload.caller,
            memberOwner: payload.memberOwner,
            boostAmount: payload.boostAmount,
            promisedWaitingPhases: payload.promisedWaitingPhases,
            prevPromisedWaitingPhases: payload.prevPromisedWaitingPhases,
            govPowerAdded: payload.govPowerAdded,
            govPower: payload.govPower,
            boostShares: payload.boostShares,
            totalBoostShares: payload.totalBoostShares,
            totalBoostPower: payload.totalBoostPower,
            totalGovPower: payload.totalGovPower
        });
    }

    function _liquidityStakeAbandonedPayload(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        address caller,
        uint256 promisedWaitingPhases,
        uint256 liquidityShares,
        uint256 lpToFeeLp,
        uint256 govPowerRemoved
    ) private view returns (LiquidityStakeAbandonedPayload memory payload) {
        TotalStake storage totals = _totalStake[tokenAddress];

        payload.tokenAddress = tokenAddress;
        payload.round = round;
        payload.memberId = memberId;
        payload.caller = caller;
        payload.promisedWaitingPhases = promisedWaitingPhases;
        payload.liquidityShares = liquidityShares;
        payload.lpToFeeLp = lpToFeeLp;
        payload.govPowerRemoved = govPowerRemoved;
        payload.totalLiquidityShares = totals.totalLiquidityShares;
        payload.totalWithdrawableLp = totals.lastWithdrawableLp;
        payload.totalFeeLp = totals.lastFeeLp;
        payload.totalGovPower = _roundHistory.totalGovPower(tokenAddress, round);
    }

    function _emitLiquidityStakeAbandoned(LiquidityStakeAbandonedPayload memory payload) private {
        // forge-lint: disable-next-item(reentrancy-events)
        emit LiquidityStakeAbandoned({
            tokenAddress: payload.tokenAddress,
            round: payload.round,
            memberId: payload.memberId,
            caller: payload.caller,
            promisedWaitingPhases: payload.promisedWaitingPhases,
            liquidityShares: payload.liquidityShares,
            lpToFeeLp: payload.lpToFeeLp,
            govPowerRemoved: payload.govPowerRemoved,
            totalLiquidityShares: payload.totalLiquidityShares,
            totalWithdrawableLp: payload.totalWithdrawableLp,
            totalFeeLp: payload.totalFeeLp,
            totalGovPower: payload.totalGovPower
        });
    }

    function _addLiquidity(
        address tokenAddress,
        address pair,
        uint256 round,
        uint256 tokenAmount,
        uint256 parentTokenAmount
    ) private returns (AddedLiquidity memory added) {
        (PairSnapshot memory snapshot, , uint256 withdrawableLpBefore) = _reclassifyLiquidity(tokenAddress, pair, round);

        (added.tokenAmount, added.parentTokenAmount) =
            _optimalAmounts(tokenAmount, parentTokenAmount, snapshot.reserveToken, snapshot.reserveParent);

        address parentTokenAddress = ILOVE20Token(tokenAddress).PARENT_TOKEN_ADDRESS();
        IERC20(tokenAddress).safeTransferFrom(msg.sender, address(this), added.tokenAmount);
        uint256 parentBalanceBefore = IERC20(parentTokenAddress).balanceOf(address(this));
        IERC20(parentTokenAddress).safeTransferFrom(msg.sender, address(this), added.parentTokenAmount);
        uint256 received = IERC20(parentTokenAddress).balanceOf(address(this)) - parentBalanceBefore;
        if (received != added.parentTokenAmount) {
            revert InexactTokenTransfer(parentTokenAddress, added.parentTokenAmount, received);
        }
        IERC20(tokenAddress).safeTransfer(pair, added.tokenAmount);
        parentBalanceBefore = IERC20(parentTokenAddress).balanceOf(pair);
        IERC20(parentTokenAddress).safeTransfer(pair, added.parentTokenAmount);
        received = IERC20(parentTokenAddress).balanceOf(pair) - parentBalanceBefore;
        if (received != added.parentTokenAmount) {
            revert InexactTokenTransfer(parentTokenAddress, added.parentTokenAmount, received);
        }

        added.lpMinted = IUniswapV2Pair(pair).mint(address(this));
        if (added.lpMinted == 0) revert ZeroLiquidityMinted();

        uint256 totalLiquidityShares = _totalStake[tokenAddress].totalLiquidityShares;
        added.liquiditySharesAdded = totalLiquidityShares == 0 || withdrawableLpBefore == 0
            ? added.lpMinted
            : (totalLiquidityShares * added.lpMinted) / withdrawableLpBefore;
    }

    function _pairSnapshot(address pair, address tokenAddress) private view returns (PairSnapshot memory snapshot) {
        IUniswapV2Pair pairContract = IUniswapV2Pair(pair);
        // forge-lint: disable-next-item(unused-return)
        (uint112 reserve0, uint112 reserve1, ) = pairContract.getReserves();
        snapshot.pairTotalSupply = pairContract.totalSupply();
        if (tokenAddress == pairContract.token0()) {
            snapshot.reserveToken = uint256(reserve0);
            snapshot.reserveParent = uint256(reserve1);
        } else {
            snapshot.reserveToken = uint256(reserve1);
            snapshot.reserveParent = uint256(reserve0);
        }
        snapshot.effectiveSupply = snapshot.pairTotalSupply + _pendingProtocolFeeLp(pairContract, snapshot);
    }

    function _pendingProtocolFeeLp(IUniswapV2Pair pairContract, PairSnapshot memory snapshot)
        private
        view
        returns (uint256)
    {
        if (snapshot.pairTotalSupply == 0) return 0;
        if (_feeNumerator == 0) return 0;
        uint256 kLast = _kLastOf(pairContract);
        if (kLast == 0) return 0;
        if (_feeTo() == address(0)) return 0;

        uint256 rootK = Math.sqrt(snapshot.reserveToken * snapshot.reserveParent);
        uint256 rootKLast = Math.sqrt(kLast);
        if (rootK <= rootKLast) return 0;

        uint256 denominator = _feeDenominator * rootK + _feeNumerator * rootKLast;
        return Math.mulDiv(snapshot.pairTotalSupply, (rootK - rootKLast) * _feeNumerator, denominator);
    }

    function _kLastOf(IUniswapV2Pair pairContract) private view returns (uint256) {
        return _staticUint(address(pairContract), IUniswapV2Pair.kLast.selector);
    }

    function _feeTo() private view returns (address) {
        // forge-lint: disable-next-line(unsafe-typecast)
        return address(uint160(_staticUint(PAIR_FACTORY_ADDRESS, IUniswapV2Factory.feeTo.selector)));
    }

    function _staticUint(address target, bytes4 selector) private view returns (uint256 value) {
        (bool ok, bytes memory data) = target.staticcall(abi.encodeWithSelector(selector));
        if (!ok || data.length < 32) return 0;
        value = abi.decode(data, (uint256));
    }

    function _sqrtKForLp(
        uint256 totalLp,
        PairSnapshot memory snapshot
    ) private pure returns (uint256 sqrtKOfLp) {
        if (snapshot.effectiveSupply == 0) return 0;
        return (Math.sqrt(snapshot.reserveToken * snapshot.reserveParent) * totalLp) / snapshot.effectiveSupply;
    }

    function _previewReclassification(TotalStake storage totals, PairSnapshot memory snapshot)
        private
        view
        returns (uint256 feeLp, uint256 withdrawableLp, uint256 sqrtKOfLp)
    {
        uint256 lastFeeLp = totals.lastFeeLp;
        uint256 lastWithdrawableLp = totals.lastWithdrawableLp;
        uint256 lastSqrtKOfLp = totals.lastSqrtKOfLp;
        uint256 totalLp = lastFeeLp + lastWithdrawableLp;

        if (totalLp == 0 || lastSqrtKOfLp == 0) {
            return (lastFeeLp, lastWithdrawableLp, lastSqrtKOfLp);
        }

        uint256 currentSqrtKOfLp = _sqrtKForLp(totalLp, snapshot);
        if (currentSqrtKOfLp <= lastSqrtKOfLp) {
            return (lastFeeLp, lastWithdrawableLp, lastSqrtKOfLp);
        }

        withdrawableLp = (lastWithdrawableLp * lastSqrtKOfLp) / currentSqrtKOfLp;
        feeLp = totalLp - withdrawableLp;
        sqrtKOfLp = currentSqrtKOfLp;
    }

    function _reclassifyLiquidity(
        address tokenAddress,
        address liquidityPairAddress,
        uint256 round
    ) private returns (PairSnapshot memory snapshot, uint256 feeLp, uint256 withdrawableLp) {
        snapshot = _pairSnapshot(liquidityPairAddress, tokenAddress);
        TotalStake storage totals = _totalStake[tokenAddress];
        uint256 previousFeeLp = totals.lastFeeLp;
        uint256 previousWithdrawableLp = totals.lastWithdrawableLp;
        uint256 previousSqrtKOfLp = totals.lastSqrtKOfLp;

        uint256 sqrtKOfLp;
        (feeLp, withdrawableLp, sqrtKOfLp) = _previewReclassification(totals, snapshot);

        totals.lastFeeLp = feeLp;
        totals.lastWithdrawableLp = withdrawableLp;
        totals.lastSqrtKOfLp = sqrtKOfLp;

        if (sqrtKOfLp > previousSqrtKOfLp) {
            emit FeeReclassified({
                tokenAddress: tokenAddress,
                round: round,
                feeLpAdded: feeLp - previousFeeLp,
                withdrawableLpRemoved: previousWithdrawableLp - withdrawableLp,
                totalFeeLp: feeLp,
                totalWithdrawableLp: withdrawableLp,
                sqrtKOfLp: sqrtKOfLp,
                pairTotalSupply: snapshot.pairTotalSupply
            });
        }
    }

    function _optimalAmounts(
        uint256 tokenAmount,
        uint256 parentTokenAmount,
        uint256 reserveToken,
        uint256 reserveParent
    ) private pure returns (uint256 optimalTokenAmount, uint256 optimalParentTokenAmount) {
        if (reserveToken == 0 || reserveParent == 0) {
            return (tokenAmount, parentTokenAmount);
        }

        optimalParentTokenAmount = (tokenAmount * reserveParent) / reserveToken;
        if (optimalParentTokenAmount <= parentTokenAmount) {
            return (tokenAmount, optimalParentTokenAmount);
        }

        optimalTokenAmount = (parentTokenAmount * reserveToken) / reserveParent;
        return (optimalTokenAmount, parentTokenAmount);
    }

    // Load-bearing: the fee baseline uses only accounted LP. Direct LP transfers do not change it.
    function _updateSqrtKBaseline(
        TotalStake storage totals,
        PairSnapshot memory snapshot
    ) private {
        uint256 totalLp = totals.lastFeeLp + totals.lastWithdrawableLp;
        totals.lastSqrtKOfLp = _sqrtKForLp(totalLp, snapshot);
    }

    function _withdrawableLpForShares(
        uint256 liquidityShares,
        uint256 withdrawableLp,
        uint256 totalLiquidityShares
    ) private pure returns (uint256 lpAmount) {
        return (liquidityShares * withdrawableLp) / totalLiquidityShares;
    }

    function _tokenAmountsForLp(
        PairSnapshot memory snapshot,
        uint256 lpAmount
    ) private pure returns (uint256 tokenAmount, uint256 parentTokenAmount) {
        if (snapshot.effectiveSupply == 0) return (0, 0);
        tokenAmount = (lpAmount * snapshot.reserveToken) / snapshot.effectiveSupply;
        parentTokenAmount = (lpAmount * snapshot.reserveParent) / snapshot.effectiveSupply;
    }

    function _withdrawLiquidity(address tokenAddress, address pair, uint256 round, uint256 liquidityShares)
        private
        returns (
            uint256 tokenAmount,
            uint256 parentTokenAmount,
            uint256 withdrawableLpBurned,
            uint256 withdrawableLpToMember
        )
    {
        TotalStake storage totals = _totalStake[tokenAddress];
        PairSnapshot memory snapshot = _settleFees(tokenAddress, pair, round);

        uint256 lpAmount = _withdrawableLpForShares(liquidityShares, totals.lastWithdrawableLp, totals.totalLiquidityShares);
        totals.lastWithdrawableLp -= lpAmount;
        if (totals.totalLiquidityShares != 0) {
            uint256 liquidityPrincipal = _totalLiquidityTokenAmount[tokenAddress];
            // forge-lint: disable-next-line(divide-before-multiply)
            _totalLiquidityTokenAmount[tokenAddress] =
                liquidityPrincipal - (liquidityShares * liquidityPrincipal) / totals.totalLiquidityShares;
        }
        totals.totalLiquidityShares -= liquidityShares;

        if (lpAmount > 0) {
            if (_canBurn(lpAmount, snapshot)) {
                withdrawableLpBurned = lpAmount;
                IERC20(pair).safeTransfer(pair, lpAmount);
                (tokenAmount, parentTokenAmount) = _burnLp(IUniswapV2Pair(pair), tokenAddress, msg.sender);
            } else {
                withdrawableLpToMember = lpAmount;
                IERC20(pair).safeTransfer(msg.sender, lpAmount);
            }
            snapshot = _pairSnapshot(pair, tokenAddress);
        }

        _updateSqrtKBaseline(totals, snapshot);
    }

    function _burnLp(IUniswapV2Pair pairContract, address tokenAddress, address to)
        private
        returns (uint256 tokenAmount, uint256 parentTokenAmount)
    {
        address parentTokenAddress = ILOVE20Token(tokenAddress).PARENT_TOKEN_ADDRESS();
        uint256 tokenBalanceBefore = IERC20(tokenAddress).balanceOf(to);
        uint256 parentBalanceBefore = IERC20(parentTokenAddress).balanceOf(to);
        // forge-lint: disable-next-line(reentrancy-no-eth)
        (uint256 amount0, uint256 amount1) = pairContract.burn(to);
        if (tokenAddress == pairContract.token0()) {
            (tokenAmount, parentTokenAmount) = (amount0, amount1);
        } else {
            (tokenAmount, parentTokenAmount) = (amount1, amount0);
        }
        uint256 received = IERC20(tokenAddress).balanceOf(to) - tokenBalanceBefore;
        if (received != tokenAmount) revert InexactTokenTransfer(tokenAddress, tokenAmount, received);
        received = IERC20(parentTokenAddress).balanceOf(to) - parentBalanceBefore;
        if (received != parentTokenAmount) revert InexactTokenTransfer(parentTokenAddress, parentTokenAmount, received);
    }

    function _settleFees(
        address tokenAddress,
        address pair,
        uint256 round
    ) private returns (PairSnapshot memory snapshot) {
        uint256 feeLp;
        (snapshot, feeLp, ) = _reclassifyLiquidity(tokenAddress, pair, round);

        uint256 settlementUnit = Math.mulDiv(snapshot.effectiveSupply, FEE_SETTLEMENT_RATIO, PRECISION);
        if (settlementUnit == 0 || feeLp < settlementUnit) {
            return snapshot;
        }
        if (_lastSettlePhase[tokenAddress] == round) {
            return snapshot;
        }
        if (!_canBurn(settlementUnit, snapshot)) {
            return snapshot;
        }

        return _realizeFees(tokenAddress, pair, settlementUnit, round);
    }

    function _canBurn(uint256 lpAmount, PairSnapshot memory snapshot) private pure returns (bool) {
        return lpAmount * snapshot.reserveToken >= snapshot.effectiveSupply
            && lpAmount * snapshot.reserveParent >= snapshot.effectiveSupply;
    }

    function _realizeFees(
        address tokenAddress,
        address pair,
        uint256 processedFeeLp,
        uint256 round
    ) private returns (PairSnapshot memory snapshot) {
        TotalStake storage totals = _totalStake[tokenAddress];
        IUniswapV2Pair pairContract = IUniswapV2Pair(pair);
        _lastSettlePhase[tokenAddress] = round;

        IERC20(pair).safeTransfer(pair, processedFeeLp);
        (uint256 tokenBurned, uint256 parentTokenBurned) = _burnLp(pairContract, tokenAddress, address(this));

        _totalParentTokenBurned[tokenAddress] += parentTokenBurned;

        uint256 totalTokenBurned = tokenBurned;
        if (parentTokenBurned > 0) {
            totalTokenBurned += _swapParentTokenForToken(tokenAddress, pair, parentTokenBurned);
        }
        if (totalTokenBurned > 0) {
            // forge-lint: disable-next-line(reentrancy-no-eth)
            ILOVE20Token(tokenAddress).burn(totalTokenBurned);
        }
        _totalBurnedToken[tokenAddress] += totalTokenBurned;

        totals.lastFeeLp -= processedFeeLp;
        snapshot = _pairSnapshot(pair, tokenAddress);
        _updateSqrtKBaseline(totals, snapshot);

        uint256 burnedTokenTotal = _totalBurnedToken[tokenAddress];
        uint256 parentTokenBurnedTotal = _totalParentTokenBurned[tokenAddress];

        // forge-lint: disable-next-item(reentrancy-events)
        emit FeesSettled({
            tokenAddress: tokenAddress,
            round: round,
            feeLpBurned: processedFeeLp,
            tokenBurned: totalTokenBurned,
            parentTokenBurned: parentTokenBurned,
            totalBurnedToken: burnedTokenTotal,
            totalParentTokenBurned: parentTokenBurnedTotal,
            totalFeeLp: totals.lastFeeLp
        });
    }

    function _swapParentTokenForToken(address tokenAddress, address pair, uint256 parentTokenAmount)
        private
        returns (uint256 tokenAmountOut)
    {
        address parentTokenAddress = ILOVE20Token(tokenAddress).PARENT_TOKEN_ADDRESS();
        address[] memory path = new address[](2);
        path[0] = parentTokenAddress;
        path[1] = tokenAddress;

        uint256[] memory amounts = IUniswapV2Router02(ROUTER_ADDRESS).getAmountsOut(parentTokenAmount, path);
        uint256 amountOutMin = amounts[amounts.length - 1];

        // forge-lint: disable-next-line(reentrancy-no-eth)
        IERC20(parentTokenAddress).forceApprove(ROUTER_ADDRESS, parentTokenAmount);
        uint256 parentBalanceBefore = IERC20(parentTokenAddress).balanceOf(pair);
        uint256 tokenBalanceBefore = IERC20(tokenAddress).balanceOf(address(this));
        // forge-lint: disable-next-item(reentrancy-no-eth)
        amounts = IUniswapV2Router02(ROUTER_ADDRESS).swapExactTokensForTokens(
            parentTokenAmount, amountOutMin, path, address(this), block.timestamp
        );
        tokenAmountOut = amounts[amounts.length - 1];
        uint256 received = IERC20(parentTokenAddress).balanceOf(pair) - parentBalanceBefore;
        if (received != parentTokenAmount) revert InexactTokenTransfer(parentTokenAddress, parentTokenAmount, received);
        received = IERC20(tokenAddress).balanceOf(address(this)) - tokenBalanceBefore;
        if (received != tokenAmountOut) revert InexactTokenTransfer(tokenAddress, tokenAmountOut, received);
    }

    function _govPowerOf(MemberStake storage member) private view returns (uint256) {
        return member.liquidityShares * member.promisedWaitingPhases;
    }
}
