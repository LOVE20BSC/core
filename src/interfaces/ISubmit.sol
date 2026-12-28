// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

enum ExecutorMode { NoCallback, Callback }

struct ProposalHead {
    uint256 id;
    uint256 author;
    uint256 createAtBlock;
}

struct ProposalBody {
    string title;
    string details;
    address executor;
    ExecutorMode executorMode;
    bytes creationData;
}

struct ProposalInfo {
    ProposalHead head;
    ProposalBody body;
}

struct SubmitInfo {
    uint256 submitterId;
    uint256 proposalId;
}
interface ISubmitErrors {
    error TitleEmpty();
    error TitleTooLong(
        uint256 length,
        uint256 maxLength
    );
    error DetailsTooLong(
        uint256 length,
        uint256 maxLength
    );
    error CreationDataTooLarge(
        uint256 length,
        uint256 maxLength
    );
    error ZeroExecutorAddress();
    error CallbackExecutorNotContract(address executor);
    error NotMemberOwner(uint256 memberId);
    error RoundNotCurrent(
        uint256 round,
        uint256 current
    );
    error ZeroTotalGovPower(address tokenAddress);
    error ProposalNotFound(
        address tokenAddress,
        uint256 proposalId
    );
    error InsufficientGovPower(
        address tokenAddress,
        uint256 memberId,
        uint256 required,
        uint256 available
    );
    error SubmitRoundFull(
        address tokenAddress,
        uint256 round,
        uint256 limit
    );
    error ProposalAlreadySubmitted(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    );
    error MemberAlreadySubmitted(
        address tokenAddress,
        uint256 round,
        uint256 memberId
    );
}
interface ISubmitEvents {
    event ProposalCreated(
        address indexed tokenAddress,
        uint256 indexed proposalId,
        uint256 indexed authorId,
        address executor,
        ExecutorMode executorMode,
        bytes creationData,
        string title,
        string details
    );

    event ProposalSubmitted(
        address indexed tokenAddress,
        uint256 round,
        uint256 indexed submitterId,
        uint256 indexed proposalId
    );
}

interface ISubmit is ISubmitErrors, ISubmitEvents {
    function STAKE_ADDRESS() external view returns (address);
    function PHASE_ADDRESS() external view returns (address);
    function MEMBER_NFT_ADDRESS() external view returns (address);

    function SUBMIT_MIN_RATIO() external view returns (uint256);
    function MAX_TITLE_LENGTH() external view returns (uint256);
    function MAX_DETAILS_LENGTH() external view returns (uint256);
    function MAX_CREATION_DATA_BYTES() external view returns (uint256);

    function currentRound() external view returns (uint256);

    function canSubmit(
        address tokenAddress,
        uint256 memberId
    ) external view returns (bool);

    function submitNewProposal(
        address tokenAddress,
        uint256 memberId,
        ProposalBody calldata proposalBody,
        bytes calldata submitData,
        uint256 expectedRound
    ) external returns (uint256 proposalId);

    function submit(
        address tokenAddress,
        uint256 memberId,
        uint256 proposalId,
        bytes calldata submitData,
        uint256 expectedRound
    ) external;

    function isSubmitted(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) external view returns (bool);

    function proposalIds(address tokenAddress, uint256 offset, uint256 limit, bool reverse)
        external view returns (uint256[] memory proposalIdList, uint256 totalCount);

    function proposalIdsByExecutor(
        address tokenAddress,
        address executor,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory proposalIdList, uint256 totalCount);

    function proposalIdsByAuthor(
        address tokenAddress,
        uint256 author,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory proposalIdList, uint256 totalCount);

    function proposalIdsByAuthorByExecutor(
        address tokenAddress,
        uint256 author,
        address executor,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (uint256[] memory proposalIdList, uint256 totalCount);

    function proposalInfosByProposalIds(
        address tokenAddress,
        uint256[] calldata requestedProposalIds
    ) external view returns (ProposalInfo[] memory);

    function proposalExecutor(address tokenAddress, uint256 proposalId)
        external
        view
        returns (address executor, ExecutorMode executorMode);

    function proposalCreatedRound(
        address tokenAddress,
        uint256 proposalId
    ) external view returns (uint256 createdRound);

    function submitInfos(
        address tokenAddress,
        uint256 round,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (SubmitInfo[] memory submitInfoList, uint256 totalCount);

    function submitInfosByExecutor(
        address tokenAddress,
        uint256 round,
        address executor,
        uint256 offset,
        uint256 limit,
        bool reverse
    ) external view returns (SubmitInfo[] memory submitInfoList, uint256 totalCount);

    function proposalIdBySubmitterId(
        address tokenAddress,
        uint256 round,
        uint256 submitterId
    ) external view returns (uint256 proposalId);

    function submitterIdByProposalId(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) external view returns (uint256 submitterId);
}
