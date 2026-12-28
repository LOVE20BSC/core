// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {MintIntegrationFixture} from "./MintRealIntegration.t.sol";
import {RealV2Factory, RealV2Pair, RealV2Router} from "../compat/RealV2.sol";
import {ProposalBody, ExecutorMode} from "../../src/interfaces/ISubmit.sol";
import {IMintErrors} from "../../src/interfaces/IMint.sol";
import {IVoteErrors} from "../../src/interfaces/IVote.sol";

contract GovernanceLifecycleTest is MintIntegrationFixture {
    uint256 private constant ROUNDS = 24;
    uint256 private constant CLAIM_DELAY = 3;
    address private constant NEXT_OWNER = address(0x1003);

    RealV2Pair private pair;
    uint256 private proposalId;
    uint256 private initialSupply;
    uint256 private reserved;
    uint256 private minted;
    uint256 private cancelled;
    uint256[] private participated;
    mapping(uint256 round => uint256) private pool;
    mapping(uint256 round => bool) private voted;

    function setUp() public {
        RealV2Factory factory = new RealV2Factory();
        _deployCore(address(factory), address(new RealV2Router(address(factory))));
        pair = RealV2Pair(factory.getPair(address(token), address(rootToken)));
        initialSupply = token.totalSupply();
        _advanceToProposalRoundWithStake();
        _approveBothTokens(member1, type(uint256).max);
        vm.prank(member1);
        stake.stakeBoost(address(token), BOOST_AMOUNT, 1, 1, type(uint256).max);
        ProposalBody memory body = ProposalBody("Recurring", "", member2, ExecutorMode.NoCallback, "");
        vm.prank(member2);
        proposalId = submit.submitNewProposal(address(token), 2, body, "", 1);
    }

    /// @dev Member 2 votes every round. Member 1 alternates owners during four unlock cycles.
    /// Delayed claims cross both position changes and NFT transfers.
    function testFuzzGovernanceAcrossOwnershipAndStakeCycles(uint24 participation) external {
        for (uint256 round = 1; round <= ROUNDS + CLAIM_DELAY; round++) {
            assertEq(phase.currentPhase(), round, "phase");
            if (round <= ROUNDS) {
                bool selected = (uint256(participation) & (1 << (round - 1))) != 0;
                _exerciseRound(round, selected);
            }
            if (round > CLAIM_DELAY) _settleRound(round - CLAIM_DELAY);
            _checkLedgers();
            vm.roll(block.number + BLOCKS_PER_ROUND);
            vm.warp(block.timestamp + TIME_PER_ROUND);
        }
        (uint256[] memory history, uint256 count) = vote.votedRoundsByMemberId(address(token), 1, 0, ROUNDS, false);
        assertEq(count, participated.length, "history length across transfers");
        for (uint256 i = 0; i < count; i++) assertEq(history[i], participated[i], "history order");
        (, count) = vote.votedRoundsByMemberId(address(token), 2, 0, 0, false);
        assertEq(count, ROUNDS, "continuous participation");
    }

    function _exerciseRound(uint256 round, bool selected) private {
        address holder = memberNFT.ownerOf(1);
        if (round % 6 == 5) {
            assertTrue(!stake.canWithdraw(address(token), 1), "waiting period");
            address recipient = holder == member1 ? NEXT_OWNER : member1;
            vm.prank(holder);
            memberNFT.transferFrom(holder, recipient, 1);
            vm.prank(holder);
            vm.expectRevert(abi.encodeWithSelector(IMintErrors.NotMemberOwner.selector, 1));
            mint.mintGovReward(address(token), round - 1, 1, holder);
        } else if (round % 6 == 0) {
            assertTrue(stake.canWithdraw(address(token), 1), "unlock survives transfer");
            vm.prank(holder);
            stake.withdraw(address(token), 1, type(uint256).max);
            _approveBothTokens(holder, type(uint256).max);
            vm.startPrank(holder);
            stake.stakeLiquidity(address(token), 3000, 3000, 1, 1, type(uint256).max);
            stake.stakeBoost(address(token), BOOST_AMOUNT, 1, 1, type(uint256).max);
            vm.stopPrank();
        }
        if (round > 1) {
            vm.prank(member2);
            submit.submit(address(token), 2, proposalId, "", round);
        }
        // Both reward pools use 10% of the unreserved supply in this fixture.
        pool[round] = (token.MAX_SUPPLY() - initialSupply - (reserved - cancelled)) / 10;
        reserved += 2 * pool[round];
        _cast(member2, 2, 100, round);
        if (round % 6 != 5 && (selected || round % 6 == 4)) {
            voted[round] = true;
            participated.push(round);
            _cast(holder, 1, 40, round);
            _cast(holder, 1, 20, round);
        }
        if (round % 6 == 4) {
            vm.prank(holder);
            stake.unstake(address(token), 1);
            assertEq(stake.govPower(address(token), round, 1), 0, "power removed");
            assertEq(stake.boostPower(address(token), round, 1), 0, "boost removed");
            vm.expectRevert(abi.encodeWithSelector(IVoteErrors.ZeroGovPower.selector, address(token), 1));
            _cast(holder, 1, 1, round);
        }
    }

    function _cast(address holder, uint256 memberId, uint256 amount, uint256 round) private {
        uint256[] memory ids = new uint256[](1);
        uint256[] memory amounts = new uint256[](1);
        ids[0] = proposalId;
        amounts[0] = amount;
        vm.prank(holder);
        vote.vote(address(token), memberId, ids, amounts, new bytes[](0), round);
    }

    function _settleRound(uint256 round) private {
        address community = address(token);
        uint256 votes = voted[round] ? 160 : 100;
        assertEq(vote.totalVoteAmount(community, round), votes, "frozen votes");
        assertEq(vote.totalVoterBoost(community, round), voted[round] ? BOOST_AMOUNT : 0, "frozen boost");
        assertEq(mint.govReward(community, round), pool[round], "governance pool");
        assertEq(mint.proposalReward(community, round), pool[round], "proposal pool");
        uint256 boostPool = pool[round] - pool[round] / 2;
        if (voted[round]) {
            _claim(round, 1, _calculateExpectedVoteReward(pool[round], 60, votes), boostPool);
        } else {
            mint.cancelUnusedBoostReward(community, round);
            mint.cancelUnusedBoostReward(community, round);
            cancelled += boostPool;
        }
        _claim(round, 2, _calculateExpectedVoteReward(pool[round], 100, votes), 0);
        vm.prank(member2);
        assertEq(mint.mintProposalReward(community, round, proposalId, member2), pool[round], "sole proposal");
        minted += pool[round];
    }

    function _claim(uint256 round, uint256 memberId, uint256 expectedVote, uint256 expectedBoost) private {
        address holder = memberNFT.ownerOf(memberId);
        uint256 beforeClaim = token.balanceOf(holder);
        vm.prank(holder);
        (uint256 byVote, uint256 byBoost) = mint.mintGovReward(address(token), round, memberId, holder);
        assertEq(byVote, expectedVote, "vote payout");
        assertEq(byBoost, expectedBoost, "boost payout");
        assertEq(token.balanceOf(holder) - beforeClaim, expectedVote + expectedBoost, "current owner receives funds");
        minted += expectedVote + expectedBoost;
    }

    function _checkLedgers() private view {
        address community = address(token);
        assertEq(mint.totalRewardReserved(community), reserved, "one reservation per round");
        assertEq(mint.totalRewardMinted(community), minted, "minted");
        assertEq(mint.totalRewardCancelled(community), cancelled, "cancelled");
        assertEq(mint.reservedAvailable(community), reserved - minted - cancelled, "pending and rounding");
        assertEq(token.totalSupply(), initialSupply + minted, "supply");
        uint256 counts = launch.remainingLaunchCount(community, 1) + launch.remainingLaunchCount(community, 2);
        assertEq(launch.issuedLaunchCount(community), counts, "launch count follows identities");
        (, uint256 totalLp, uint256 withdrawable, uint256 fees, uint256 boosts,,,) = stake.totalStake(community);
        assertEq(pair.balanceOf(address(stake)), totalLp, "LP backing");
        assertEq(totalLp, withdrawable + fees, "LP split");
        assertEq(token.balanceOf(address(stake)), boosts, "boost backing");
    }
}
