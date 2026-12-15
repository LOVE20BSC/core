// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {IVote} from "./interfaces/IVote.sol";
import {ISubmit} from "./interfaces/ISubmit.sol";
import {ILaunch} from "./interfaces/ILaunch.sol";
import {IPhase} from "./interfaces/IPhase.sol";
import {IMemberNFT} from "./interfaces/IMemberNFT.sol";
import {ILOVE20Token} from "./interfaces/ILOVE20Token.sol";
import {IMint, CancelReason, ProposalRewardStatus} from "./interfaces/IMint.sol";

contract Mint is IMint {
    uint256 private constant PRECISION = 1e18;
    uint256 private constant VOTE_POOL_DIVISOR = 2;

    struct ProposalCancellationState {
        uint256 voteAmount;
        uint256 amount;
    }

    struct ProposalRewardVotes {
        uint256 voteAmount;
        uint256 totalVoteAmount;
        uint256 minVoteAmount;
        bool belowThreshold;
        bool qualified;
    }

    // tokenAddress => cumulative reward reserved across rounds
    mapping(address => uint256) internal _totalRewardReserved;
    // tokenAddress => cumulative reward minted across rounds
    mapping(address => uint256) internal _totalRewardMinted;
    // tokenAddress => cumulative reward cancelled across rounds
    mapping(address => uint256) internal _totalRewardCancelled;

    // tokenAddress => round => governance reward pool
    mapping(address => mapping(uint256 => uint256)) internal _govReward;
    // tokenAddress => round => proposal reward pool
    mapping(address => mapping(uint256 => uint256)) internal _proposalReward;
    // tokenAddress => round => whether the unused boost pool has been cancelled
    mapping(address => mapping(uint256 => bool)) internal _unusedBoostRewardCancelled;
    // tokenAddress => round => whether the reward pools have been reserved
    mapping(address => mapping(uint256 => bool)) internal _isRewardReserved;

    // tokenAddress => round => proposalId => reward settlement status
    mapping(address => mapping(uint256 => mapping(uint256 => ProposalRewardStatus))) internal _proposalRewardStatus;
    // tokenAddress => round => votes and floored shares processed by proposal cancellations
    mapping(address => mapping(uint256 => ProposalCancellationState)) internal _proposalCancellationProgress;
    // tokenAddress => round => memberId => whether the governance reward is settled
    mapping(address => mapping(uint256 => mapping(uint256 => bool))) internal _govMinted;

    // tokenAddress => memberId => minted reward credit not yet converted into launch count
    mapping(address => mapping(uint256 => uint256)) internal _launchCredit;

    address public VOTE_ADDRESS;
    address public SUBMIT_ADDRESS;
    address public LAUNCH_ADDRESS;
    address public MEMBER_NFT_ADDRESS;
    address public PHASE_ADDRESS;
    uint256 public PROPOSAL_REWARD_MIN_VOTE_RATIO;
    uint256 public ROUND_REWARD_GOV_RATIO;
    uint256 public ROUND_REWARD_PROPOSAL_RATIO;

    function totalRewardReserved(address tokenAddress) external view returns (uint256) {
        return _totalRewardReserved[tokenAddress];
    }

    function totalRewardMinted(address tokenAddress) external view returns (uint256) {
        return _totalRewardMinted[tokenAddress];
    }

    function totalRewardCancelled(address tokenAddress) external view returns (uint256) {
        return _totalRewardCancelled[tokenAddress];
    }

    function govReward(address tokenAddress, uint256 round) external view returns (uint256) {
        return _govReward[tokenAddress][round];
    }

    function proposalReward(address tokenAddress, uint256 round) external view returns (uint256) {
        return _proposalReward[tokenAddress][round];
    }

    function launchCredit(address tokenAddress, uint256 memberId) external view returns (uint256) {
        return _launchCredit[tokenAddress][memberId];
    }

    // forge-lint: disable-next-item(missing-zero-check)
    constructor(
        address phaseAddress,
        address voteAddress,
        address submitAddress,
        address launchAddress,
        address memberNFTAddress,
        uint256 proposalRewardMinVoteRatio,
        uint256 roundRewardGovRatio,
        uint256 roundRewardProposalRatio
    ) {
        VOTE_ADDRESS = voteAddress;
        SUBMIT_ADDRESS = submitAddress;
        LAUNCH_ADDRESS = launchAddress;
        MEMBER_NFT_ADDRESS = memberNFTAddress;
        PHASE_ADDRESS = phaseAddress;
        PROPOSAL_REWARD_MIN_VOTE_RATIO = proposalRewardMinVoteRatio;
        ROUND_REWARD_GOV_RATIO = roundRewardGovRatio;
        ROUND_REWARD_PROPOSAL_RATIO = roundRewardProposalRatio;
    }

    modifier onlyVote() {
        if (msg.sender != VOTE_ADDRESS) revert NotVoteContract(msg.sender);
        _;
    }

    function reserveRoundReward(address tokenAddress, uint256 round) external onlyVote {
        uint256 current = IPhase(PHASE_ADDRESS).currentPhase();
        if (round == 0 || round != current) revert RoundNotCurrent(round, current);
        if (!ILaunch(LAUNCH_ADDRESS).isLOVE20Token(tokenAddress)) revert TokenNotRegistered(tokenAddress);
        if (_isRewardReserved[tokenAddress][round]) return;

        uint256 available = rewardAvailable(tokenAddress);
        uint256 gov = Math.mulDiv(available, ROUND_REWARD_GOV_RATIO, PRECISION);
        uint256 proposal = Math.mulDiv(available, ROUND_REWARD_PROPOSAL_RATIO, PRECISION);
        _govReward[tokenAddress][round] = gov;
        _proposalReward[tokenAddress][round] = proposal;
        _totalRewardReserved[tokenAddress] += gov + proposal;
        _isRewardReserved[tokenAddress][round] = true;
        // forge-lint: disable-next-item(reentrancy-events)
        emit RoundRewardReserved({
            tokenAddress: tokenAddress,
            round: round,
            govReward: gov,
            proposalReward: proposal,
            totalRewardReserved: _totalRewardReserved[tokenAddress]
        });
    }

    function cancelUnusedBoostReward(address tokenAddress, uint256 round) external {
        _checkSettlementRound(tokenAddress, round);

        uint256 govRewardAmount = _govReward[tokenAddress][round];
        if (govRewardAmount == 0 || _unusedBoostRewardCancelled[tokenAddress][round]) return;
        if (IVote(VOTE_ADDRESS).totalVoterBoost(tokenAddress, round) != 0) return;

        _unusedBoostRewardCancelled[tokenAddress][round] = true;
        uint256 boostPoolAmount = govRewardAmount - (govRewardAmount / VOTE_POOL_DIVISOR);
        _cancelRewardPool(tokenAddress, round, boostPoolAmount, CancelReason.BoostPoolCancelled);
    }

    function _checkSettlementRound(address tokenAddress, uint256 round) private view {
        // forge-lint: disable-next-item(calls-loop, require-revert-in-loop)
        if (!ILaunch(LAUNCH_ADDRESS).isLOVE20Token(tokenAddress)) revert TokenNotRegistered(tokenAddress);

        // forge-lint: disable-next-item(calls-loop, require-revert-in-loop)
        if (round == 0 || IPhase(PHASE_ADDRESS).currentPhase() <= round) {
            revert RoundNotEnded(round);
        }
    }

    function cancelProposalReward(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) external {
        if (_checkProposalRewardSettlement(tokenAddress, round, proposalId) == ProposalRewardStatus.Cancelled) return;

        ProposalRewardVotes memory votes = _proposalRewardVotes(tokenAddress, round, proposalId);
        if (votes.voteAmount == 0 || votes.qualified) return;

        uint256 pool = _proposalReward[tokenAddress][round];
        uint256 amount = _proposalRewardAmountByVotes(pool, votes);
        _proposalRewardStatus[tokenAddress][round][proposalId] = ProposalRewardStatus.Cancelled;

        ProposalCancellationState storage progress = _proposalCancellationProgress[tokenAddress][round];
        progress.voteAmount += votes.voteAmount;
        progress.amount += amount;
        _totalRewardCancelled[tokenAddress] += amount;

        emit ProposalRewardCancelled({
            tokenAddress: tokenAddress,
            round: round,
            proposalId: proposalId,
            amount: amount,
            totalRewardCancelled: _totalRewardCancelled[tokenAddress]
        });

        // Load-bearing: Counting each below-threshold proposal once makes equality proof that only rounding dust remains.
        if (progress.voteAmount == votes.totalVoteAmount) {
            _cancelRewardPool(tokenAddress, round, pool - progress.amount, CancelReason.ProposalPoolCancelled);
        }
    }

    function _cancelRewardPool(address tokenAddress, uint256 round, uint256 amount, CancelReason reason) private {
        if (amount == 0) return;
        _totalRewardCancelled[tokenAddress] += amount;
        // slither-disable-next-line reentrancy-events
        // forge-lint: disable-next-item(reentrancy-events)
        emit RewardCancelled({
            tokenAddress: tokenAddress,
            round: round,
            amount: amount,
            totalRewardCancelled: _totalRewardCancelled[tokenAddress],
            reason: reason
        });
    }

    modifier onlyProposalExecutor(
        address tokenAddress,
        uint256 proposalId
    ) {
        // forge-lint: disable-next-item(unused-return)
        (address executor, ) = ISubmit(SUBMIT_ADDRESS).proposalExecutor(tokenAddress, proposalId);
        if (msg.sender != executor) {
            revert NotProposalExecutor(msg.sender, executor);
        }
        _;
    }

    function mintProposalReward(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        address recipient
    ) external onlyProposalExecutor(tokenAddress, proposalId) returns (uint256 amount) {
        if (recipient == address(0)) {
            revert ZeroRecipientAddress();
        }

        if (_checkProposalRewardSettlement(tokenAddress, round, proposalId) == ProposalRewardStatus.Cancelled) {
            revert ProposalRewardAlreadyCancelled(tokenAddress, round, proposalId);
        }

        {
            ProposalRewardVotes memory votes = _proposalRewardVotes(tokenAddress, round, proposalId);
            if (votes.belowThreshold) {
                revert ProposalBelowThreshold(tokenAddress, round, proposalId, votes.voteAmount, votes.minVoteAmount);
            }
            uint256 pool = _proposalReward[tokenAddress][round];
            if (pool == 0) {
                revert ProposalPoolEmpty(tokenAddress, round);
            }
            amount = _proposalRewardAmountByVotes(pool, votes);
            if (amount == 0) {
                revert ProposalRewardRoundedToZero(tokenAddress, round, proposalId);
            }
        }

        _proposalRewardStatus[tokenAddress][round][proposalId] = ProposalRewardStatus.Minted;
        _totalRewardMinted[tokenAddress] += amount;

        ILOVE20Token(tokenAddress).mint(recipient, amount);

        // forge-lint: disable-next-item(reentrancy-events)
        emit ProposalRewardMinted({
            tokenAddress: tokenAddress,
            round: round,
            proposalId: proposalId,
            recipient: recipient,
            amount: amount,
            totalRewardMinted: _totalRewardMinted[tokenAddress]
        });

        return amount;
    }

    // forge-lint: disable-next-item(require-revert-in-loop)
    modifier onlyMemberOwner(uint256 memberId) {
        if (IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId) != msg.sender) {
            revert NotMemberOwner(memberId);
        }
        _;
    }

    function mintGovReward(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        address recipient
    ) external onlyMemberOwner(memberId) returns (uint256 voteReward, uint256 boostReward) {
        return _mintGovReward(tokenAddress, round, memberId, recipient);
    }

    function mintGovRewards(
        address tokenAddress,
        uint256[] calldata rounds,
        uint256 memberId,
        address recipient
    ) external onlyMemberOwner(memberId) returns (
        uint256[] memory voteRewards,
        uint256[] memory boostRewards
    ) {
        uint256 length = rounds.length;
        voteRewards = new uint256[](length);
        boostRewards = new uint256[](length);

        for (uint256 i = 0; i < length; i++) {
            (voteRewards[i], boostRewards[i]) = _mintGovReward(tokenAddress, rounds[i], memberId, recipient);
        }

        return (voteRewards, boostRewards);
    }

    function proposalRewardSettlement(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) external view returns (uint256 amount, ProposalRewardStatus status) {
        // forge-lint: disable-next-item(unused-return)
        ISubmit(SUBMIT_ADDRESS).proposalExecutor(tokenAddress, proposalId);

        status = _proposalRewardStatus[tokenAddress][round][proposalId];
        ProposalRewardVotes memory votes = _proposalRewardVotes(tokenAddress, round, proposalId);
        if (status == ProposalRewardStatus.Cancelled || votes.qualified) {
            amount = _proposalRewardAmountByVotes(_proposalReward[tokenAddress][round], votes);
        }
    }

    // forge-lint: disable-next-item(calls-loop)
    function _govRewardCalculation(
        address tokenAddress,
        uint256 round,
        uint256 memberId
    ) internal view returns (
        uint256 voteReward,
        uint256 boostReward,
        bool minted
    ) {
        minted = _govMinted[tokenAddress][round][memberId];

        uint256 memberVoteAmount = IVote(VOTE_ADDRESS).voteAmountByMemberId(tokenAddress, round, memberId);
        if (memberVoteAmount == 0) {
            return (0, 0, minted);
        }

        uint256 totalVoteAmount = IVote(VOTE_ADDRESS).totalVoteAmount(tokenAddress, round);
        if (totalVoteAmount == 0) {
            return (0, 0, minted);
        }

        uint256 govRewardAmount = _govReward[tokenAddress][round];
        uint256 votePoolAmount = govRewardAmount / VOTE_POOL_DIVISOR;
        uint256 boostPoolAmount = govRewardAmount - votePoolAmount;

        // forge-lint: disable-next-line(divide-before-multiply)
        voteReward = (votePoolAmount * memberVoteAmount) / totalVoteAmount;

        uint256 totalVoterBoost = IVote(VOTE_ADDRESS).totalVoterBoost(tokenAddress, round);
        if (totalVoterBoost == 0) {
            boostReward = 0;
        } else {
            uint256 voterBoost = IVote(VOTE_ADDRESS).voterBoost(
                tokenAddress,
                round,
                memberId
            );
            boostReward = (boostPoolAmount * voterBoost) / totalVoterBoost;
        }

        return (voteReward, boostReward, minted);
    }

    function govRewardByMemberId(
        address tokenAddress,
        uint256 round,
        uint256 memberId
    ) external view returns (
        uint256 voteReward,
        // forge-lint: disable-next-item(unused-return)
        uint256 boostReward,
        bool minted
    ) {
        IMemberNFT(MEMBER_NFT_ADDRESS).ownerOf(memberId);

        return _govRewardCalculation(tokenAddress, round, memberId);
    }

    function isProposalIdWithReward(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) external view returns (bool) {
        return _proposalRewardVotes(tokenAddress, round, proposalId).qualified;
    }

    function rewardAvailable(address tokenAddress) public view returns (uint256) {
        ILOVE20Token token = ILOVE20Token(tokenAddress);
        return (token.MAX_SUPPLY() - token.totalSupply()) - reservedAvailable(tokenAddress);
    }

    function reservedAvailable(address tokenAddress) public view returns (uint256) {
        return _totalRewardReserved[tokenAddress] - _totalRewardMinted[tokenAddress] - _totalRewardCancelled[tokenAddress];
    }

    function _checkProposalRewardSettlement(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) private view returns (ProposalRewardStatus status) {
        _checkSettlementRound(tokenAddress, round);
        status = _proposalRewardStatus[tokenAddress][round][proposalId];
        if (status == ProposalRewardStatus.Minted) {
            revert ProposalRewardAlreadyMinted(tokenAddress, round, proposalId);
        }
    }

    function _proposalRewardVotes(
        address tokenAddress,
        uint256 round,
        uint256 proposalId
    ) private view returns (ProposalRewardVotes memory votes) {
        IVote vote = IVote(VOTE_ADDRESS);
        votes.voteAmount = vote.voteAmountByProposalId(tokenAddress, round, proposalId);
        votes.totalVoteAmount = vote.totalVoteAmount(tokenAddress, round);
        votes.minVoteAmount = _minProposalVoteAmount(votes.totalVoteAmount);
        votes.belowThreshold = votes.voteAmount < votes.minVoteAmount;
        votes.qualified = votes.voteAmount > 0 && !votes.belowThreshold;
    }

    function _proposalRewardAmountByVotes(
        uint256 proposalRewardPool,
        ProposalRewardVotes memory votes
    ) private pure returns (uint256) {
        if (votes.totalVoteAmount == 0) return 0;
        return Math.mulDiv(proposalRewardPool, votes.voteAmount, votes.totalVoteAmount);
    }

    function _minProposalVoteAmount(uint256 totalVoteAmount) internal view returns (uint256) {
        return Math.mulDiv(totalVoteAmount, PROPOSAL_REWARD_MIN_VOTE_RATIO, PRECISION, Math.Rounding.Ceil);
    }

    // forge-lint: disable-next-item(calls-loop)
    function _updateLaunchCredit(
        address tokenAddress,
        uint256 memberId,
        uint256 mintedAmount
    ) internal {
        ILaunch launch = ILaunch(LAUNCH_ADDRESS);
        uint256 issuedCount = launch.issuedLaunchCount(tokenAddress);
        uint256 maxCount = launch.MAX_LAUNCH_COUNT();
        if (issuedCount >= maxCount) {
            return;
        }

        ILOVE20Token token = ILOVE20Token(tokenAddress);
        uint256 totalSupplyBeforeMint = token.totalSupply() - mintedAmount;
        uint256 threshold = Math.mulDiv(
            token.MAX_SUPPLY() - totalSupplyBeforeMint, launch.LAUNCH_COUNT_THRESHOLD_RATIO(), PRECISION, Math.Rounding.Ceil
        );
        if (threshold == 0) {
            return;
        }

        // forge-lint: disable-next-line(missing-events-access-control)
        _launchCredit[tokenAddress][memberId] += mintedAmount;

        uint256 maxNewCount = maxCount - issuedCount;
        uint256 count = _launchCredit[tokenAddress][memberId] / threshold;
        if (count > maxNewCount) {
            count = maxNewCount;
        }

        if (count > 0) {
            // forge-lint: disable-next-line(divide-before-multiply)
            _launchCredit[tokenAddress][memberId] -= count * threshold;
            launch.addLaunchCount(tokenAddress, memberId, count);
        }
    }
    // forge-lint: disable-next-item(calls-loop, require-revert-in-loop)
    function _mintGovReward(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        address recipient
    ) private returns (uint256 voteReward, uint256 boostReward) {
        if (recipient == address(0)) {
            revert ZeroRecipientAddress();
        }

        _checkSettlementRound(tokenAddress, round);

        if (_govMinted[tokenAddress][round][memberId]) {
            revert MemberRewardAlreadyMinted(tokenAddress, round, memberId);
        }

        (voteReward, boostReward, ) = _govRewardCalculation(tokenAddress, round, memberId);

        if (voteReward + boostReward == 0) {
            if (IVote(VOTE_ADDRESS).voteAmountByMemberId(tokenAddress, round, memberId) == 0) {
                revert MemberHasNoVote(tokenAddress, round, memberId);
            }
            if (_govReward[tokenAddress][round] == 0) {
                revert MemberRewardPoolEmpty(tokenAddress, round);
            }
            revert MemberRewardRoundedToZero(tokenAddress, round, memberId);
        }

        // forge-lint: disable-next-line(missing-events-access-control)
        _govMinted[tokenAddress][round][memberId] = true;

        uint256 mintAmount = voteReward + boostReward;
        _totalRewardMinted[tokenAddress] += mintAmount;

        if (mintAmount > 0) {
            ILOVE20Token(tokenAddress).mint(recipient, mintAmount);
            _updateLaunchCredit(tokenAddress, memberId, mintAmount);
        }

        _emitGovRewardMinted(tokenAddress, round, memberId, voteReward, boostReward);

        return (voteReward, boostReward);
    }

    function _emitGovRewardMinted(
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256 voteReward,
        uint256 boostReward
    ) private {
        // forge-lint: disable-next-item(reentrancy-events)
        emit GovRewardMinted({
            tokenAddress: tokenAddress,
            round: round,
            memberId: memberId,
            voteReward: voteReward,
            boostReward: boostReward,
            totalRewardMinted: _totalRewardMinted[tokenAddress]
        });
    }
}
