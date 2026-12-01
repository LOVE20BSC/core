// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Mint} from "../src/Mint.sol";
import {LOVE20Token} from "../src/LOVE20Token.sol";
import {ProposalRewardStatus} from "../src/interfaces/IMint.sol";
import {ISubmitErrors, ExecutorMode} from "../src/interfaces/ISubmit.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

contract MintRewardQueriesTest {
    Mint mint;
    LOVE20Token token;
    uint256 totalVoteAmountValue = 100;
    uint256 memberVoteAmount = 10;
    uint256 proposalVoteAmount = 20;
    uint256 totalBoost = 50;
    uint256 memberBoost = 5;
    uint256 currentPhaseValue = 1;
    uint256 public LAUNCH_COUNT_THRESHOLD_RATIO = 1e16;
    uint256 public constant MAX_LAUNCH_COUNT = 1000;
    mapping(address => uint256) public issuedLaunchCount;

    function setupMint(uint256 supply, uint256 maxSupply, uint256 govRatio, uint256 proposalRatio) internal {
        mint = new Mint(
            address(this),
            address(this),
            address(this),
            address(this),
            address(this),
            5e16,
            govRatio,
            proposalRatio
        );
        token = new LOVE20Token("Test", "TST", supply, maxSupply, address(this), address(mint), address(this));
        if (totalVoteAmountValue != 0) mint.reserveRoundReward(address(token), 1);
        currentPhaseValue = type(uint256).max;
    }

    function PHASE_ADDRESS() external view returns (address) {
        return address(this);
    }

    function isLOVE20Token(address tokenAddress) external view returns (bool) {
        return tokenAddress == address(token);
    }

    function currentPhase() external view returns (uint256) {
        return currentPhaseValue;
    }

    function ownerOf(uint256 id) external view returns (address) {
        if (id != 1) revert IERC721Errors.ERC721NonexistentToken(id);
        return address(this);
    }

    function totalVoteAmount(address, uint256) external view returns (uint256) {
        return totalVoteAmountValue;
    }

    function voteAmountByMemberId(address, uint256, uint256 id) external view returns (uint256) {
        return id == 1 ? memberVoteAmount : 0;
    }

    function voteAmountByProposalId(address, uint256, uint256 id) external view returns (uint256) {
        return id == 1 ? proposalVoteAmount : 0;
    }

    function votedProposalIds(address, uint256, uint256, uint256 limit, bool)
        external
        pure
        returns (uint256[] memory ids, uint256 total)
    {
        total = 1;
        ids = new uint256[](limit == 0 ? 0 : 1);
        if (ids.length > 0) {
            ids[0] = 1;
        }
    }

    function totalVoterBoost(address, uint256) external view returns (uint256) {
        return totalBoost;
    }

    function voterBoost(address, uint256, uint256) external view returns (uint256) {
        return memberBoost;
    }

    function proposalExecutor(address tokenAddress, uint256 id) external pure returns (address, ExecutorMode) {
        if (id == 0 || id > 1) revert ISubmitErrors.ProposalNotFound(tokenAddress, id);
        return (address(0xBEEF), ExecutorMode.NoCallback);
    }

    function addLaunchCount(address community, uint256, uint256 count) external {
        require(msg.sender == address(mint));
        issuedLaunchCount[community] += count;
    }

    function testProposalRewardQuotesTheReservedPool() public {
        setupMint(1000, 10000, 0, 1e17);
        (uint256 amount, ProposalRewardStatus status) = mint.proposalRewardSettlement(address(token), 1, 1);
        require(amount == 180 && status == ProposalRewardStatus.Unsettled, "proposal gets 20/100 of the pool");
    }

    function testGovRewardQuotesTheReservedPool() public {
        setupMint(1000, 10000, 1e17, 0);
        (uint256 voteReward, uint256 boostReward, bool minted) =
            mint.govRewardByMemberId(address(token), 1, 1);
        require(voteReward == 45 && boostReward == 45 && !minted, "10 percent of each half of 900");
    }

    function testEligibleProposalReturnsTrueBeforeSettlement() public {
        setupMint(1000, 10000, 0, 1e17);
        require(mint.isProposalIdWithReward(address(token), 1, 1), "20/100 >= 5% threshold");
    }

    function testBelowThresholdReturnsFalseBeforeSettlement() public {
        proposalVoteAmount = 4;
        setupMint(1000, 10000, 0, 1e17);
        require(!mint.isProposalIdWithReward(address(token), 1, 1), "4/100 < 5% threshold");
        (uint256 amount,) = mint.proposalRewardSettlement(address(token), 1, 1);
        require(amount == 0, "ineligible returns zero");
    }

    function testQuotesStayFixedWhenAvailableSupplyChanges() public {
        setupMint(1000, 10000, 1e17, 1e17);
        (uint256 voteBefore, uint256 boostBefore,) = mint.govRewardByMemberId(address(token), 1, 1);
        (uint256 proposalBefore,) = mint.proposalRewardSettlement(address(token), 1, 1);
        uint256 availableBefore = mint.rewardAvailable(address(token));

        token.burn(100);
        require(mint.rewardAvailable(address(token)) == availableBefore + 100, "available supply changed");
        (uint256 voteAfter, uint256 boostAfter,) = mint.govRewardByMemberId(address(token), 1, 1);
        (uint256 proposalAfter,) = mint.proposalRewardSettlement(address(token), 1, 1);

        require(voteAfter == voteBefore && boostAfter == boostBefore, "gov quote uses frozen pool");
        require(proposalAfter == proposalBefore, "proposal quote uses frozen pool");
    }

    function testZeroVoteRoundReturnsZero() public {
        totalVoteAmountValue = 0;
        memberVoteAmount = 0;
        proposalVoteAmount = 0;
        setupMint(1000, 10000, 1e17, 1e17);

        (uint256 voteReward, uint256 boostReward, bool minted) =
            mint.govRewardByMemberId(address(token), 1, 1);
        require(voteReward == 0 && boostReward == 0 && !minted, "zero votes");

        (uint256 amount,) = mint.proposalRewardSettlement(address(token), 1, 1);
        require(amount == 0, "zero proposal votes");
    }
}
