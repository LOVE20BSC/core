// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {IVote} from "./interfaces/IVote.sol";
import {IPhase} from "./interfaces/IPhase.sol";
import {IStake} from "./interfaces/IStake.sol";
import {ISubmit, ExecutorMode} from "./interfaces/ISubmit.sol";
import {IMemberNFT} from "./interfaces/IMemberNFT.sol";
import {IMint} from "./interfaces/IMint.sol";
import {IProposalExecutor} from "./interfaces/IProposalExecutor.sol";
import {Pagination} from "@libs/Pagination.sol";
import {SafeCast} from "@openzeppelin/contracts/utils/math/SafeCast.sol";

contract Vote is IVote {
    using Pagination for uint256[];

    address public STAKE_ADDRESS;
    address public SUBMIT_ADDRESS;
    address public PHASE_ADDRESS;
    address public MEMBER_NFT_ADDRESS;
    address public immutable MINT_ADDRESS;

    // tokenAddress => round => totalVoteAmount
    mapping(address => mapping(uint256 => uint256)) internal _totalVoteAmountByRound;
    // tokenAddress => round => proposalId => voteAmount
    mapping(address => mapping(uint256 => mapping(uint256 => uint256))) internal _voteAmountByProposalId;

    // tokenAddress => round => memberId => voteAmount
    mapping(address => mapping(uint256 => mapping(uint256 => uint256))) internal _voteAmountByMemberId;
    // tokenAddress => round => memberId => proposalId => voteAmount
    mapping(address => mapping(uint256 => mapping(uint256 => mapping(uint256 => uint256)))) internal
        _voteAmountByMemberIdByProposalId;

    // tokenAddress => round => proposalIds
    mapping(address => mapping(uint256 => uint256[])) internal _votedProposalIds;
    // tokenAddress => round => executor => proposalIds
    mapping(address => mapping(uint256 => mapping(address => uint256[]))) internal _votedProposalIdsByExecutor;
    // tokenAddress => round => memberId => proposalIds
    mapping(address => mapping(uint256 => mapping(uint256 => uint256[]))) internal _votedProposalIdsByMemberId;
    // tokenAddress => round => memberId => executor => proposalIds
    mapping(address => mapping(uint256 => mapping(uint256 => mapping(address => uint256[]))))
        internal _votedProposalIdsByMemberIdByExecutor;

    // tokenAddress => round => proposalId => memberIds
    mapping(address => mapping(uint256 => mapping(uint256 => uint256[]))) internal _voterIdsByProposalId;

    // tokenAddress => round => memberId => boost power snapshot for the round
    mapping(address => mapping(uint256 => mapping(uint256 => uint256))) internal _voterBoostByMemberId;
    // tokenAddress => round => totalVoterBoost
    mapping(address => mapping(uint256 => uint256)) internal _totalVoterBoostByRound;

    // One entry per active round. Solidity packs four round numbers per storage slot.
    mapping(address tokenAddress => mapping(uint256 memberId => uint64[])) internal _votedRoundsByMemberId;

    // forge-lint: disable-next-item(missing-zero-check)
    constructor(
        address phaseAddress,
        address stakeAddress,
        address submitAddress,
        address memberNFTAddress,
        address mintAddress
    ) {
        STAKE_ADDRESS = stakeAddress;
        SUBMIT_ADDRESS = submitAddress;
        PHASE_ADDRESS = phaseAddress;
        MEMBER_NFT_ADDRESS = memberNFTAddress;
        MINT_ADDRESS = mintAddress;
    }

    modifier onlyMemberOwner(uint256 memberId) {
        if (IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId) != msg.sender) {
            revert NotMemberOwner(memberId);
        }
        _;
    }

    function vote(
        address tokenAddress,
        uint256 memberId,
        uint256[] calldata proposalIds,
        uint256[] calldata voteAmounts,
        bytes[] calldata voteData,
        uint256 expectedRound
    ) external onlyMemberOwner(memberId) {
        if (proposalIds.length == 0) {
            revert ProposalIdsEmpty();
        }
        if (proposalIds.length != voteAmounts.length) {
            revert ProposalVoteAmountsLengthMismatch(proposalIds.length, voteAmounts.length);
        }
        if (voteData.length != 0 && voteData.length != proposalIds.length) {
            revert VoteDataLengthMismatch(proposalIds.length, voteData.length);
        }
        uint256 round = currentRound();
        if (round != expectedRound) revert RoundNotCurrent(expectedRound, round);
        uint256 voteLimit = _maxVoteAmount(tokenAddress, round, memberId);
        if (voteLimit == 0) {
            revert ZeroGovPower(tokenAddress, memberId);
        }

        for (uint256 i = 0; i < proposalIds.length; i++) {
            bytes memory proposalVoteData = "";
            if (voteData.length != 0) {
                proposalVoteData = voteData[i];
            }
            _vote(tokenAddress, round, memberId, proposalIds[i], voteAmounts[i], voteLimit, proposalVoteData, i == 0);
        }
    }

    function currentRound() public view returns (uint256) {
        return IPhase(PHASE_ADDRESS).currentPhase();
    }

    function isRoundEnded(uint256 round) public view returns (bool) {
        if (round == 0) {
            return false;
        }
        return IPhase(PHASE_ADDRESS).currentPhase() > round;
    }

    function maxVoteAmount(address tokenAddress, uint256 memberId) public view returns (uint256) {
        return _maxVoteAmount(tokenAddress, currentRound(), memberId);
    }

    function totalVoteAmount(address tokenAddress, uint256 round) external view returns (uint256) {
        return _totalVoteAmountByRound[tokenAddress][round];
    }

    function voteAmountByProposalId(address tokenAddress, uint256 round, uint256 proposalId)
        external
        view
        returns (uint256)
    {
        return _voteAmountByProposalId[tokenAddress][round][proposalId];
    }

    function voteAmountByMemberId(address tokenAddress, uint256 round, uint256 memberId)
        external
        view
        returns (uint256)
    {
        return _voteAmountByMemberId[tokenAddress][round][memberId];
    }

    function voteAmountByMemberIdByProposalId(address tokenAddress, uint256 round, uint256 memberId, uint256 proposalId)
        external
        view
        returns (uint256)
    {
        return _voteAmountByMemberIdByProposalId[tokenAddress][round][memberId][proposalId];
    }

    function isProposalIdVoted(address tokenAddress, uint256 round, uint256 proposalId) external view returns (bool) {
        return _voteAmountByProposalId[tokenAddress][round][proposalId] > 0;
    }

    function votedProposalIds(address tokenAddress, uint256 round, uint256 offset, uint256 limit, bool reverse)
        external
        view
        returns (uint256[] memory proposalIds, uint256 totalCount)
    {
        return _votedProposalIds[tokenAddress][round].paginate(offset, limit, reverse);
    }

    function votedProposalIdsByExecutor(
        address tokenAddress,
        uint256 round,
        address executor,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory proposalIds, uint256 totalCount) {
        return _votedProposalIdsByExecutor[tokenAddress][round][executor].paginate(offset, limit, reverse);
    }

    function voterIdsByProposalId(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory voterIds, uint256 totalCount) {
        return _voterIdsByProposalId[tokenAddress][round][proposalId].paginate(offset, limit, reverse);
    }

    function votedRoundsByMemberId(
        address tokenAddress,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory rounds, uint256 totalCount) {
        uint64[] storage history = _votedRoundsByMemberId[tokenAddress][memberId];
        totalCount = history.length;
        uint256 count = Pagination.pageCount(totalCount, offset, limit);
        rounds = new uint256[](count);
        for (uint256 i = 0; i < count; ++i) {
            rounds[i] = history[Pagination.pageIndex(totalCount, offset, i, reverse)];
        }
    }

    function votedProposalIdsByMemberId(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory proposalIds, uint256[] memory voteAmounts, uint256 totalCount) {
        (proposalIds, totalCount) =
            _votedProposalIdsByMemberId[tokenAddress][round][memberId].paginate(offset, limit, reverse);
        voteAmounts = new uint256[](proposalIds.length);
        for (uint256 i = 0; i < proposalIds.length; i++) {
            voteAmounts[i] = _voteAmountByMemberIdByProposalId[tokenAddress][round][memberId][proposalIds[i]];
        }
    }

    function votedProposalIdsByMemberIdByExecutor(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        address executor,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory proposalIds, uint256[] memory voteAmounts, uint256 totalCount) {
        (proposalIds, totalCount) =
            _votedProposalIdsByMemberIdByExecutor[tokenAddress][round][memberId][executor].paginate(
                offset, limit, reverse
            );
        voteAmounts = new uint256[](proposalIds.length);
        for (uint256 i = 0; i < proposalIds.length; i++) {
            voteAmounts[i] = _voteAmountByMemberIdByProposalId[tokenAddress][round][memberId][proposalIds[i]];
        }
    }

    function voteAmountsByMemberIdByProposalIds(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256[] calldata proposalIds
    ) external view returns (uint256[] memory voteAmounts) {
        voteAmounts = new uint256[](proposalIds.length);
        for (uint256 i = 0; i < proposalIds.length; i++) {
            voteAmounts[i] = _voteAmountByMemberIdByProposalId[tokenAddress][round][memberId][proposalIds[i]];
        }
    }

    function voterBoost(address tokenAddress, uint256 round, uint256 memberId)
        external
        view
        returns (uint256)
    {
        return _voterBoostByMemberId[tokenAddress][round][memberId];
    }

    function totalVoterBoost(address tokenAddress, uint256 round) external view returns (uint256) {
        return _totalVoterBoostByRound[tokenAddress][round];
    }

    function _recordVoterBoost(address tokenAddress, uint256 round, uint256 memberId) private {
        uint256 previous = _voterBoostByMemberId[tokenAddress][round][memberId];
        // forge-lint: disable-next-item(calls-loop)
        uint256 observed = IStake(STAKE_ADDRESS).boostPower(tokenAddress, round, memberId);
        if (observed > previous) {
            _voterBoostByMemberId[tokenAddress][round][memberId] = observed;
            _totalVoterBoostByRound[tokenAddress][round] += observed - previous;
        }
    }

    function _vote(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256 proposalId,
        uint256 voteAmount,
        uint256 voteLimit,
        bytes memory voteData,
        bool firstInBatch
    ) internal {
        if (voteAmount == 0) {
            // forge-lint: disable-next-line(require-revert-in-loop)
            revert ZeroVoteAmount(tokenAddress, round, proposalId);
        }

        // forge-lint: disable-next-item(calls-loop)
        (address executor, ExecutorMode executorMode) =
            ISubmit(SUBMIT_ADDRESS).proposalExecutor(tokenAddress, proposalId);
        // forge-lint: disable-next-item(calls-loop)
        if (!ISubmit(SUBMIT_ADDRESS).isSubmitted(tokenAddress, round, proposalId)) {
            // forge-lint: disable-next-line(require-revert-in-loop)
            revert ProposalNotSubmitted(tokenAddress, round, proposalId);
        }

        // Read after validating the first proposal and before any executor callback in this batch.
        if (firstInBatch) _recordVoterBoost(tokenAddress, round, memberId);

        {
            bool isFirstVoteByMember = _voteAmountByMemberIdByProposalId[tokenAddress][round][memberId][proposalId] == 0;
            bool isFirstVoteOnProposal = _voteAmountByProposalId[tokenAddress][round][proposalId] == 0;
            uint256 cumulativeVoteAmount = _voteAmountByMemberId[tokenAddress][round][memberId] + voteAmount;
            if (cumulativeVoteAmount > voteLimit) {
                // forge-lint: disable-next-item(require-revert-in-loop)
                revert VoteLimitExceeded(tokenAddress, round, memberId, cumulativeVoteAmount, voteLimit);
            }

            if (cumulativeVoteAmount == voteAmount) {
                _votedRoundsByMemberId[tokenAddress][memberId].push(SafeCast.toUint64(round));
            }
            _totalVoteAmountByRound[tokenAddress][round] += voteAmount;
            _voteAmountByProposalId[tokenAddress][round][proposalId] += voteAmount;
            _voteAmountByMemberId[tokenAddress][round][memberId] = cumulativeVoteAmount;
            _voteAmountByMemberIdByProposalId[tokenAddress][round][memberId][proposalId] += voteAmount;

            if (isFirstVoteByMember) {
                if (isFirstVoteOnProposal) {
                    _votedProposalIds[tokenAddress][round].push(proposalId);
                    _votedProposalIdsByExecutor[tokenAddress][round][executor].push(proposalId);
                }
                _votedProposalIdsByMemberId[tokenAddress][round][memberId].push(proposalId);
                _votedProposalIdsByMemberIdByExecutor[tokenAddress][round][memberId][executor].push(proposalId);
                _voterIdsByProposalId[tokenAddress][round][proposalId].push(memberId);
            }
        }

        if (_totalVoteAmountByRound[tokenAddress][round] == voteAmount) {
            // forge-lint: disable-next-item(calls-loop)
            IMint(MINT_ADDRESS).reserveRoundReward(tokenAddress, round);
        }

        _emitVoteCast(tokenAddress, round, memberId, proposalId, voteAmount);

        if (executorMode == ExecutorMode.Callback && executor != address(0)) {
            // forge-lint: disable-next-item(calls-loop, reentrancy-events)
            IProposalExecutor(executor).onProposalVoted(tokenAddress, round, proposalId, memberId, voteAmount, voteData);
        }
    }

    function _maxVoteAmount(address tokenAddress, uint256 round, uint256 memberId) internal view returns (uint256) {
        return IStake(STAKE_ADDRESS).govPower(tokenAddress, round, memberId);
    }

    function _emitVoteCast(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256 proposalId,
        uint256 voteAmount
    ) private {
        // forge-lint: disable-next-item(reentrancy-events)
        emit VoteCast({
            tokenAddress: tokenAddress,
            round: round,
            voterId: memberId,
            proposalId: proposalId,
            voteAmount: voteAmount,
            voteAmountTotal: _voteAmountByMemberId[tokenAddress][round][memberId],
            totalVoteAmount: _totalVoteAmountByRound[tokenAddress][round],
            voterBoost: _voterBoostByMemberId[tokenAddress][round][memberId],
            totalVoterBoost: _totalVoterBoostByRound[tokenAddress][round]
        });
    }
}
