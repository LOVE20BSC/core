// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

interface IVoteErrors {
    error NotMemberOwner(uint256 memberId);
    error RoundNotCurrent(
        uint256 round,
        uint256 current
    );
    error ZeroGovPower(
        address tokenAddress,
        uint256 memberId
    );
    error ProposalIdsEmpty();
    error ProposalVoteAmountsLengthMismatch(
        uint256 proposalIdsLength,
        uint256 voteAmountsLength
    );
    error VoteDataLengthMismatch(
        uint256 proposalIdsLength,
        uint256 voteDataLength
    );
    error ProposalNotSubmitted(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    );
    error ZeroVoteAmount(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    );
    error VoteLimitExceeded(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256 cumulativeVoteAmount,
        uint256 maxVoteAmount
    );
}

interface IVoteEvents {
    event VoteCast(
        address indexed tokenAddress,
        uint256 round,
        uint256 indexed voterId,
        uint256 indexed proposalId,
        uint256 voteAmount,
        uint256 voteAmountTotal,
        uint256 totalVoteAmount,
        uint256 voterBoost,
        uint256 totalVoterBoost
    );
}

interface IVote is IVoteErrors, IVoteEvents {
    function PHASE_ADDRESS() external view returns (address);
    function STAKE_ADDRESS() external view returns (address);
    function SUBMIT_ADDRESS() external view returns (address);
    function MEMBER_NFT_ADDRESS() external view returns (address);
    function MINT_ADDRESS() external view returns (address);

    function vote(
        address tokenAddress,
        uint256 memberId,
        uint256[] calldata proposalIds,
        uint256[] calldata voteAmounts,
        bytes[] calldata voteData,
        uint256 expectedRound
    ) external;

    function currentRound() external view returns (uint256);

    function isRoundEnded(uint256 round) external view returns (bool);

    function maxVoteAmount(address tokenAddress, uint256 memberId) external view returns (uint256);

    function totalVoteAmount(address tokenAddress, uint256 round) external view returns (uint256);

    function voteAmountByProposalId(address tokenAddress, uint256 round, uint256 proposalId)
        external
        view
        returns (uint256);

    function voteAmountByMemberId(address tokenAddress, uint256 round, uint256 memberId)
        external
        view
        returns (uint256);

    function voteAmountByMemberIdByProposalId(address tokenAddress, uint256 round, uint256 memberId, uint256 proposalId)
        external
        view
        returns (uint256);

    function isProposalIdVoted(address tokenAddress, uint256 round, uint256 proposalId) external view returns (bool);

    function votedProposalIds(address tokenAddress, uint256 round, uint256 offset, uint256 limit, bool reverse)
        external
        view
        returns (uint256[] memory proposalIds, uint256 totalCount);

    function votedProposalIdsByExecutor(
        address tokenAddress,
        uint256 round,
        address executor,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory proposalIds, uint256 totalCount);

    function voterIdsByProposalId(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory voterIds, uint256 totalCount);

    function votedRoundsByMemberId(
        address tokenAddress,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory rounds, uint256 totalCount);

    function votedProposalIdsByMemberId(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory proposalIds, uint256[] memory voteAmounts, uint256 totalCount);

    function votedProposalIdsByMemberIdByExecutor(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        address executor,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory proposalIds, uint256[] memory voteAmounts, uint256 totalCount);

    function voteAmountsByMemberIdByProposalIds(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256[] calldata proposalIds
    ) external view returns (uint256[] memory voteAmounts);

    function voterBoost(address tokenAddress, uint256 round, uint256 memberId)
        external
        view
        returns (uint256);

    function totalVoterBoost(address tokenAddress, uint256 round) external view returns (uint256);
}
