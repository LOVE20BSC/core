// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Mint} from "../../src/Mint.sol";
import {LOVE20Token} from "../../src/LOVE20Token.sol";
import {Phase} from "../../src/Phase.sol";
import {Vote} from "../../src/Vote.sol";
import {Submit, ProposalBody} from "../../src/Submit.sol";
import {Stake} from "../../src/Stake.sol";
import {DexConfig} from "../../src/interfaces/IStake.sol";
import {Launch} from "../../src/Launch.sol";
import {MemberNFT} from "../../src/MemberNFT.sol";
import {LaunchInitParams, DistributorMode} from "../../src/interfaces/ILaunch.sol";
import {ExecutorMode} from "../../src/interfaces/ISubmit.sol";
import {ILOVE20Token} from "../../src/interfaces/ILOVE20Token.sol";
import {ILaunch} from "../../src/interfaces/ILaunch.sol";
import {IProposalExecutor} from "../../src/interfaces/IProposalExecutor.sol";
import {IMint, IMintErrors, ProposalRewardStatus} from "../../src/interfaces/IMint.sol";
import {IVoteErrors} from "../../src/interfaces/IVote.sol";

interface TestVm {
    function prank(address) external;
    function startPrank(address) external;
    function stopPrank() external;
    function warp(uint256) external;
    function roll(uint256) external;
    function snapshotState() external returns (uint256);
    function revertToState(uint256 snapshotId) external returns (bool);
    function expectRevert(bytes calldata) external;
    function getNonce(address) external view returns (uint256);
    function computeCreateAddress(address, uint256) external view returns (address);
}

abstract contract MintIntegrationFixture {
    TestVm constant vm = TestVm(address(uint160(uint256(keccak256("hevm cheat code")))));

    // Test constants - from mathematical model
    uint256 constant STAKE_AMOUNT_MEMBER1 = 5000;
    uint256 constant STAKE_AMOUNT_MEMBER2 = 3000;
    uint256 constant VOTE_AMOUNT_MEMBER1 = 100;
    uint256 constant VOTE_AMOUNT_MEMBER2 = 60;
    uint256 constant BLOCKS_PER_ROUND = 1000;
    uint256 constant TIME_PER_ROUND = 3600;  // 1 hour, matching Phase targetSeconds
    uint256 constant BLOCKS_PAST_ROUND0 = 200;
    uint256 constant PROMISED_WAITING_PHASES = 1;
    uint256 constant TOKEN_TRANSFER_AMOUNT = 10000;
    uint256 constant BOOST_AMOUNT = 300;

    // Configuration constants - must match constructor parameters
    uint256 constant ROUND_REWARD_GOV_RATIO = 1e17;              // 10%
    uint256 constant ROUND_REWARD_PROPOSAL_RATIO = 1e17;         // 10%
    uint256 constant PROPOSAL_REWARD_MIN_VOTE_RATIO = 5e16;      // 5%
    uint256 constant BOOST_STAKE_SUPPLY_FACTOR = 2;
    uint256 constant BOOST_STAKE_MULTIPLIER = 5;

    // Real contracts
    Phase public phase;
    MemberNFT public memberNFT;
    Mint public mint;
    Vote public vote;
    Submit public submit;
    Stake public stake;
    Launch public launch;

    LOVE20Token public rootToken;

    // Test accounts
    address public owner = address(this);
    address public distributor = address(0x9001);
    address public member1 = address(0x1001);
    address public member2 = address(0x1002);

    // First token created by Launch
    LOVE20Token public token;

    function _deployCore(address pairFactory, address swapRouter) internal {
        // ========== Phase 1: Deploy all contracts (new) ==========

        // Deploy Phase (constructor, no dependencies)
        phase = new Phase(
            100,   // originBlocks
            1000,  // originPhaseBlocks
            3600,  // targetSeconds (1 hour)
            10,    // adjustThreshold
            50     // syncObservationLimit
        );

        // Deploy root parent token
        rootToken = new LOVE20Token(
            "RootCommunity",
            "ROOT",
            1000000,      // initial supply
            100000000,    // max supply
            owner,
            owner,        // minter (not address(0))
            address(this) // parentTokenAddress (code-bearing test contract)
        );

        // Deploy core contracts in dependency order:
        // Launch -> MemberNFT -> Stake -> Submit -> Vote -> Mint
        uint256 nonce = vm.getNonce(address(this));
        address predictedMemberNFT = vm.computeCreateAddress(address(this), nonce + 1);
        address predictedVote = vm.computeCreateAddress(address(this), nonce + 4);
        address predictedMint = vm.computeCreateAddress(address(this), nonce + 5);

        // 1. Launch creates the first token; Mint and MemberNFT are predicted
        launch = new Launch(LaunchInitParams({
            mintAddress: predictedMint,
            memberNFTAddress: predictedMemberNFT,
            rootParentTokenAddress: address(rootToken),
            pairFactoryAddress: pairFactory,
            distributor: distributor,
            launchCountThresholdRatio: 1e16,           // 1% for launch count
            maxLaunchCount: 1000,
            tokenSymbolLength: 4,
            launchAmount: 50000,         // initial supply
            maxSupply: 1000000,          // max supply
            name: "TestCommunity",
            symbol: "TEST"
        }));

        token = LOVE20Token(launch.FIRST_TOKEN_ADDRESS());

        // 2. MemberNFT is built with the real first token address read from Launch
        memberNFT = new MemberNFT(
            1e18,  // BASE_DIVISOR
            4,     // BYTES_THRESHOLD
            2,     // MULTIPLIER
            20,    // MAX_NAME_LENGTH
            address(token)
        );
        require(address(memberNFT) == predictedMemberNFT, "member prediction");

        // 3. Stake needs Vote, which is not deployed yet: single-hop prediction
        stake = new Stake(
                address(phase),
                address(memberNFT),
                predictedVote,
                address(launch),
                DexConfig({router: swapRouter, pairFactory: pairFactory, swapFeeForLpRatio: 2500000000000000, swapFeeForProtocolRatio: 500000000000000}),
                1,
                // promisedWaitingPhasesMin
            100,
                // promisedWaitingPhasesMax
            3e15,
                // feeSettlementRatio from the integration profile (0.3%)
            BOOST_STAKE_SUPPLY_FACTOR,
                BOOST_STAKE_MULTIPLIER
            );

        // 4. Submit takes the real Stake address
        submit = new Submit(
            address(phase),
            address(stake),
            address(memberNFT),
            5e16  // submitMinRatio: 5%
        );

        // 5. Vote binds the predicted Mint address
        vote = new Vote(address(phase), address(stake), address(submit), address(memberNFT), predictedMint);
        require(address(vote) == predictedVote, "vote prediction");

        // 6. Mint takes the deployed dependency addresses
        mint = new Mint(
            address(phase),
            address(vote),
            address(submit),
            address(launch),
            address(memberNFT),
            PROPOSAL_REWARD_MIN_VOTE_RATIO,   // 5e16: 5%
            ROUND_REWARD_GOV_RATIO,           // 1e17: 10%
            ROUND_REWARD_PROPOSAL_RATIO       // 1e17: 10%
        );
        require(address(mint) == predictedMint, "mint prediction");

        // ========== Phase 3: Setup test state ==========

        // Transfer tokens to members for NFT minting
        _setupMembersWithTokens(TOKEN_TRANSFER_AMOUNT);

        // Mint member NFTs
        vm.prank(member1);
        token.approve(address(memberNFT), TOKEN_TRANSFER_AMOUNT);
        vm.prank(member1);
        (uint256 memberId1,) = memberNFT.mint("Alice");
        assertEq(memberId1, 1, "Member1 should have ID 1");

        vm.prank(member2);
        token.approve(address(memberNFT), TOKEN_TRANSFER_AMOUNT);
        vm.prank(member2);
        (uint256 memberId2,) = memberNFT.mint("Bob");
        assertEq(memberId2, 2, "Member2 should have ID 2");
    }

    // ==================== Helper Functions ====================

    /// @notice Setup: Transfer tokens to members
    function _setupMembersWithTokens(uint256 amount) internal {
        vm.prank(distributor);
        token.transfer(member1, amount);
        vm.prank(distributor);
        token.transfer(member2, amount);
        vm.prank(owner);
        rootToken.transfer(member1, amount);
        vm.prank(owner);
        rootToken.transfer(member2, amount);
    }

    /// @notice Setup: Approve both tokens for staking
    function _approveBothTokens(address member, uint256 amount) internal {
        vm.startPrank(member);
        token.approve(address(stake), amount);
        rootToken.approve(address(stake), amount);
        vm.stopPrank();
    }

    /// @notice Setup: Members stake liquidity with specified amounts
    function _stakeLiquidityForMembers(uint256 amount1, uint256 amount2) internal {
        // Member1 stakes
        _approveBothTokens(member1, amount1);
        vm.prank(member1);
        stake.stakeLiquidity(
            address(token),
            amount1,
            amount1,
            PROMISED_WAITING_PHASES,
            1  // memberId
        , type(uint256).max);

        // Member2 stakes
        _approveBothTokens(member2, amount2);
        vm.prank(member2);
        stake.stakeLiquidity(
            address(token),
            amount2,
            amount2,
            PROMISED_WAITING_PHASES,
            2  // memberId
        , type(uint256).max);
    }

    function _advanceToProposalRoundWithStake() internal returns (uint256 round) {
        vm.roll(block.number + BLOCKS_PAST_ROUND0);
        round = phase.currentPhase();
        assertEq(round, 1, "proposal round");
        _stakeLiquidityForMembers(STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER2);
    }

    /// @notice Setup: Vote in a round
    function _voteInRound(uint256 round, uint256 proposalId, uint256 votes1, uint256 votes2) internal {
        uint256[] memory proposalIds = new uint256[](1);
        proposalIds[0] = proposalId;

        // Member1 votes
        uint256[] memory amounts1 = new uint256[](1);
        amounts1[0] = votes1;
        vm.prank(member1);
        vote.vote(address(token), 1, proposalIds, amounts1, new bytes[](0), round);

        // Member2 votes
        uint256[] memory amounts2 = new uint256[](1);
        amounts2[0] = votes2;
        vm.prank(member2);
        vote.vote(address(token), 2, proposalIds, amounts2, new bytes[](0), round);
    }

    /// @notice Mathematical model: Calculate expected vote reward
    /// @dev Independent calculation based on business logic, not contract code
    function _calculateExpectedVoteReward(
        uint256 govRewardAmount,
        uint256 memberVoteAmount,
        uint256 totalVoteAmount
    ) internal pure returns (uint256) {
        uint256 votePoolAmount = govRewardAmount / 2;
        return (votePoolAmount * memberVoteAmount) / totalVoteAmount;
    }

    /// @notice Mathematical model: Calculate expected boost reward
    /// @dev The output-side cap is gone; the full theoretical boost is minted.
    function _calculateExpectedBoostReward(
        uint256 govRewardAmount,
        uint256 memberBoost,
        uint256 totalBoost
    ) internal pure returns (uint256 boostReward) {
        uint256 votePoolAmount = govRewardAmount / 2;
        uint256 boostPoolAmount = govRewardAmount - votePoolAmount;

        // If totalBoost is 0, no boost reward is payable
        if (totalBoost == 0) {
            return 0;
        }

        boostReward = (boostPoolAmount * memberBoost) / totalBoost;
    }

    /// @notice Mathematical model: Calculate expected proposal reward
    function _calculateExpectedProposalReward(
        uint256 proposalRewardAmount,
        uint256 proposalVoteAmount,
        uint256 totalVoteAmount
    ) internal pure returns (uint256) {
        if (totalVoteAmount == 0) return 0;
        return (proposalRewardAmount * proposalVoteAmount) / totalVoteAmount;
    }

    /// @notice Mathematical model: Calculate minimum votes for 5% threshold (ceil)
    function _calculateMinVotes(uint256 totalVoteAmount) internal pure returns (uint256) {
        // ceil(totalVoteAmount * 0.05) = ceil(totalVoteAmount * 5e16 / 1e18)
        return (totalVoteAmount * PROPOSAL_REWARD_MIN_VOTE_RATIO + 1e18 - 1) / 1e18;
    }

    // Helper functions
    function assertTrue(bool condition, string memory message) internal pure {
        require(condition, message);
    }

    function assertEq(uint256 a, uint256 b, string memory message) internal pure {
        require(a == b, message);
    }

    function assertEq(address a, address b, string memory message) internal pure {
        require(a == b, message);
    }

    function assertEq(bytes memory a, bytes memory b, string memory message) internal pure {
        require(keccak256(a) == keccak256(b), message);
    }
}

/// @title MintRealIntegration - Real contract integration tests with mathematical model verification
/// @notice Tests Mint with actual Phase/Vote/Submit/Stake/Launch contracts
/// @dev The full-flow and cross-round examples are verified against TEST_MATH_MODEL.md
contract MintRealIntegrationTest is MintIntegrationFixture {
    function setUp() public {
        _deployCore(address(new MockUniswapV2Factory()), address(new MockUniswapV2Router()));
    }

    function _beforeLaunchCreditClaims(uint256 votes2) private returns (uint256) {
        uint256 round = _advanceToProposalRoundWithStake();
        ProposalBody memory body = ProposalBody("Credit", "", member1, ExecutorMode.NoCallback, "");
        vm.prank(member1);
        uint256 proposalId = submit.submitNewProposal(address(token), 1, body, "", round);
        _voteInRound(round, proposalId, 100, votes2);
        vm.roll(block.number + BLOCKS_PER_ROUND);
        return vm.snapshotState();
    }

    function _claimInOrder(uint256 first, uint256 second) private {
        address firstOwner = memberNFT.ownerOf(first);
        address secondOwner = memberNFT.ownerOf(second);
        vm.prank(firstOwner);
        mint.mintGovReward(address(token), 1, first, firstOwner);
        vm.prank(secondOwner);
        mint.mintGovReward(address(token), 1, second, secondOwner);
    }

    function testEqualRewardsUseTheSupplyBeforeEachClaimForLaunchCredit() external {
        uint256 beforeClaims = _beforeLaunchCreditClaims(100);
        uint256 balanceBefore = token.balanceOf(member1);
        _claimInOrder(1, 2);
        assertEq(token.balanceOf(member1) - balanceBefore, 23_750, "reward when first");
        assertEq(mint.launchCredit(address(token), 1), 4750, "threshold 9500");
        assertEq(mint.launchCredit(address(token), 2), 5224, "threshold 9263");
        assertTrue(vm.revertToState(beforeClaims), "restore identical votes and supply");
        _claimInOrder(2, 1);
        assertEq(token.balanceOf(member1) - balanceBefore, 23_750, "reward when second");
        assertEq(mint.launchCredit(address(token), 2), 4750, "first credit follows order");
        assertEq(mint.launchCredit(address(token), 1), 5224, "second credit follows order");
        assertEq(launch.remainingLaunchCount(address(token), 1), 2, "member one count");
        assertEq(launch.remainingLaunchCount(address(token), 2), 2, "member two count");
    }

    function testChangingOnlyClaimOrderCanChangeTheLaunchCount() external {
        uint256 beforeClaims = _beforeLaunchCreditClaims(153);
        _claimInOrder(1, 2);
        assertEq(launch.remainingLaunchCount(address(token), 1), 1, "18774 / 9500");
        assertTrue(vm.revertToState(beforeClaims), "restore identical votes and supply");
        _claimInOrder(2, 1);
        assertEq(launch.remainingLaunchCount(address(token), 1), 2, "18774 / 9213");
    }

    // ==================== Executor acceptance paths ====================

    struct NoCallbackScenario {
        uint256 round;
        uint256 walletProposalId;
        uint256 contractProposalId;
        uint256 walletAmount;
        uint256 contractAmount;
        address walletExecutor;
        address walletRecipient;
        address contractRecipient;
    }

    function testRealIntegration_NoCallbackWalletAndContractExecutorsSettleDistinctRecipients() public {
        NoCallbackScenario memory scenario;
        scenario.walletExecutor = address(0xE0A1);
        scenario.walletRecipient = address(0xE0A2);
        scenario.contractRecipient = address(0xE0A3);
        NoCallbackExecutor contractExecutor = new NoCallbackExecutor(address(mint));

        _prepareNoCallbackScenario(contractExecutor, scenario);
        vm.roll(block.number + BLOCKS_PER_ROUND);
        _settleNoCallbackScenario(contractExecutor, scenario);
    }

    function _prepareNoCallbackScenario(
        NoCallbackExecutor contractExecutor,
        NoCallbackScenario memory scenario
    ) internal {
        scenario.round = _advanceToProposalRoundWithStake();

        vm.prank(member1);
        scenario.walletProposalId = submit.submitNewProposal(
            address(token),
            1,
            ProposalBody({
                title: "Wallet executor",
                details: "",
                executor: scenario.walletExecutor,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            scenario.round
        );

        vm.prank(member2);
        scenario.contractProposalId = submit.submitNewProposal(
            address(token),
            2,
            ProposalBody({
                title: "Contract executor",
                details: "",
                executor: address(contractExecutor),
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            scenario.round
        );

        uint256[] memory proposalIds = new uint256[](2);
        proposalIds[0] = scenario.walletProposalId;
        proposalIds[1] = scenario.contractProposalId;

        uint256[] memory member1Votes = new uint256[](2);
        member1Votes[0] = 60;
        member1Votes[1] = 40;
        vm.prank(member1);
        vote.vote(address(token), 1, proposalIds, member1Votes, new bytes[](0), scenario.round);

        uint256[] memory member2Votes = new uint256[](2);
        member2Votes[0] = 40;
        member2Votes[1] = 20;
        vm.prank(member2);
        vote.vote(address(token), 2, proposalIds, member2Votes, new bytes[](0), scenario.round);

        assertEq(contractExecutor.callbackCount(), 0, "NoCallback must not enter executor hooks");
        assertEq(
            vote.voteAmountByProposalId(address(token), scenario.round, scenario.walletProposalId),
            100,
            "wallet proposal votes"
        );
        assertEq(
            vote.voteAmountByProposalId(address(token), scenario.round, scenario.contractProposalId),
            60,
            "contract proposal votes"
        );

        (scenario.walletAmount,) =
            mint.proposalRewardSettlement(address(token), scenario.round, scenario.walletProposalId);
        (scenario.contractAmount,) =
            mint.proposalRewardSettlement(address(token), scenario.round, scenario.contractProposalId);
        assertTrue(scenario.walletAmount > 0, "wallet proposal reward");
        assertTrue(scenario.contractAmount > 0, "contract proposal reward");
    }

    function _settleNoCallbackScenario(
        NoCallbackExecutor contractExecutor,
        NoCallbackScenario memory scenario
    ) internal {
        uint256 walletRecipientBalanceBefore = token.balanceOf(scenario.walletRecipient);
        vm.prank(scenario.walletExecutor);
        uint256 walletSettled = mint.mintProposalReward(
            address(token),
            scenario.round,
            scenario.walletProposalId,
            scenario.walletRecipient
        );
        assertEq(walletSettled, scenario.walletAmount, "wallet settlement amount");
        assertEq(
            token.balanceOf(scenario.walletRecipient) - walletRecipientBalanceBefore,
            scenario.walletAmount,
            "wallet recipient transfer"
        );
        assertEq(token.balanceOf(scenario.walletExecutor), 0, "wallet executor is not recipient");

        uint256 contractRecipientBalanceBefore = token.balanceOf(scenario.contractRecipient);
        uint256 contractSettled = contractExecutor.settle(
            address(token),
            scenario.round,
            scenario.contractProposalId,
            scenario.contractRecipient
        );
        assertEq(contractSettled, scenario.contractAmount, "contract settlement amount");
        assertEq(
            token.balanceOf(scenario.contractRecipient) - contractRecipientBalanceBefore,
            scenario.contractAmount,
            "contract recipient transfer"
        );
        assertEq(token.balanceOf(address(contractExecutor)), 0, "contract executor is not recipient");

        (uint256 settledWalletAmount, ProposalRewardStatus walletStatus) =
            mint.proposalRewardSettlement(address(token), scenario.round, scenario.walletProposalId);
        (uint256 settledContractAmount, ProposalRewardStatus contractStatus) =
            mint.proposalRewardSettlement(address(token), scenario.round, scenario.contractProposalId);
        assertEq(settledWalletAmount, walletSettled, "wallet settled query amount");
        assertEq(settledContractAmount, contractSettled, "contract settled query amount");
        assertTrue(walletStatus == ProposalRewardStatus.Minted, "wallet proposal minted once");
        assertTrue(contractStatus == ProposalRewardStatus.Minted, "contract proposal minted once");

        uint256 supplyBeforeRepeat = token.totalSupply();
        vm.prank(scenario.walletExecutor);
        vm.expectRevert(
            abi.encodeWithSelector(
                IMintErrors.ProposalRewardAlreadyMinted.selector,
                address(token),
                scenario.round,
                scenario.walletProposalId
            )
        );
        mint.mintProposalReward(
            address(token),
            scenario.round,
            scenario.walletProposalId,
            scenario.walletRecipient
        );
        assertEq(token.totalSupply(), supplyBeforeRepeat, "repeat settlement must not mint");
    }

    function testRealIntegration_CallbackExecutorReceivesCreateSubmitAndVoteCalls() public {
        CallbackExecutor executor = new CallbackExecutor(address(mint));
        (uint256 voteRound, uint256 proposalId) = _exerciseCallbackProtocol(executor);

        (uint256 rewardAmount,) = mint.proposalRewardSettlement(address(token), voteRound, proposalId);
        assertTrue(rewardAmount > 0, "callback proposal reward");
        vm.roll(block.number + BLOCKS_PER_ROUND);

        address recipient = address(0xE0B1);
        uint256 balanceBefore = token.balanceOf(recipient);
        uint256 settled = executor.settle(address(token), voteRound, proposalId, recipient);
        assertEq(settled, rewardAmount, "callback executor settlement");
        assertEq(token.balanceOf(recipient) - balanceBefore, settled, "callback recipient amount");
        assertEq(token.balanceOf(address(executor)), 0, "callback executor is not recipient");
    }

    function _exerciseCallbackProtocol(CallbackExecutor executor)
        internal
        returns (uint256 voteRound, uint256 proposalId)
    {
        uint256 submitRound = _advanceToProposalRoundWithStake();
        {
            bytes memory creationData = hex"01020304";
            bytes memory firstSubmitData = hex"111213";
            vm.prank(member1);
            proposalId = submit.submitNewProposal(
                address(token),
                1,
                ProposalBody({
                    title: "Callback executor",
                    details: "real core callbacks",
                    executor: address(executor),
                    executorMode: ExecutorMode.Callback,
                    creationData: creationData
                }),
                firstSubmitData,
                submitRound
            );

            (address executorAddress, ExecutorMode executorMode) =
                submit.proposalExecutor(address(token), proposalId);
            assertEq(executorAddress, address(executor), "stored callback executor");
            assertTrue(executorMode == ExecutorMode.Callback, "stored callback mode");

            _assertCallbackCall(
                executor.createdCall(),
                address(submit),
                address(token),
                0,
                proposalId,
                0,
                0,
                creationData,
                "create callback"
            );
            _assertCallbackCall(
                executor.firstSubmittedCall(),
                address(submit),
                address(token),
                submitRound,
                proposalId,
                1,
                0,
                firstSubmitData,
                "first submit callback"
            );

            vm.roll(block.number + BLOCKS_PER_ROUND);
            voteRound = phase.currentPhase();
            bytes memory laterSubmitData = hex"212223";
            vm.prank(member1);
            submit.submit(address(token), 1, proposalId, laterSubmitData, voteRound);
            assertEq(executor.submitCallCount(), 2, "resubmit callback count");
            _assertCallbackCall(
                executor.latestSubmittedCall(),
                address(submit),
                address(token),
                voteRound,
                proposalId,
                1,
                0,
                laterSubmitData,
                "resubmit callback"
            );
        }

        {
            uint256[] memory proposalIds = new uint256[](1);
            proposalIds[0] = proposalId;
            uint256[] memory voteAmounts = new uint256[](1);
            voteAmounts[0] = 100;
            bytes[] memory voteData = new bytes[](1);
            voteData[0] = hex"31323334";
            vm.prank(member1);
            vote.vote(address(token), 1, proposalIds, voteAmounts, voteData, voteRound);

            _assertCallbackCall(
                executor.votedCall(),
                address(vote),
                address(token),
                voteRound,
                proposalId,
                1,
                100,
                voteData[0],
                "vote callback"
            );
        }
        assertEq(executor.createCallCount(), 1, "one create callback");
        assertEq(executor.voteCallCount(), 1, "one vote callback");
    }

    function testRealIntegration_CreateCallbackFailureRollsBackProposal() public {
        uint256 round = _advanceToProposalRoundWithStake();
        CallbackExecutor executor = new CallbackExecutor(address(mint));
        executor.setFailurePoint(CallbackExecutor.FailurePoint.Create);

        ProposalBody memory body = ProposalBody({
            title: "Rejected create",
            details: "",
            executor: address(executor),
            executorMode: ExecutorMode.Callback,
            creationData: hex"01"
        });
        vm.prank(member1);
        vm.expectRevert(abi.encodeWithSelector(CallbackExecutor.CreateCallbackRejected.selector));
        submit.submitNewProposal(address(token), 1, body, hex"02", round);

        (, uint256 proposalCount) = submit.proposalIds(address(token), 0, 0, false);
        assertEq(proposalCount, 0, "failed create leaves no proposal");
        assertEq(executor.createCallCount(), 0, "failed create leaves no callback state");
        assertTrue(!submit.isSubmitted(address(token), round, 1), "failed create leaves no submission");

        executor.setFailurePoint(CallbackExecutor.FailurePoint.None);
        vm.prank(member1);
        uint256 proposalId = submit.submitNewProposal(address(token), 1, body, hex"02", round);
        assertEq(proposalId, 1, "create retry uses rolled-back id and quota");
        assertEq(executor.createCallCount(), 1, "retry reaches create callback");
    }

    function testRealIntegration_SubmitCallbackFailureRollsBackProposal() public {
        uint256 round = _advanceToProposalRoundWithStake();
        CallbackExecutor executor = new CallbackExecutor(address(mint));
        executor.setFailurePoint(CallbackExecutor.FailurePoint.Submit);

        ProposalBody memory body = ProposalBody({
            title: "Rejected submit",
            details: "",
            executor: address(executor),
            executorMode: ExecutorMode.Callback,
            creationData: hex"03"
        });
        vm.prank(member1);
        vm.expectRevert(abi.encodeWithSelector(CallbackExecutor.SubmitCallbackRejected.selector));
        submit.submitNewProposal(address(token), 1, body, hex"04", round);

        (, uint256 proposalCount) = submit.proposalIds(address(token), 0, 0, false);
        assertEq(proposalCount, 0, "failed submit leaves no proposal");
        assertEq(executor.createCallCount(), 0, "failed submit rolls back create state");
        assertEq(executor.submitCallCount(), 0, "failed submit leaves no submit state");
        assertTrue(!submit.isSubmitted(address(token), round, 1), "failed submit leaves no record");

        executor.setFailurePoint(CallbackExecutor.FailurePoint.None);
        vm.prank(member1);
        uint256 proposalId = submit.submitNewProposal(address(token), 1, body, hex"04", round);
        assertEq(proposalId, 1, "submit retry uses rolled-back id and quota");
    }

    function testRealIntegration_VoteCallbackFailureRollsBackVoteAndReservation() public {
        uint256 round = _advanceToProposalRoundWithStake();
        CallbackExecutor executor = new CallbackExecutor(address(mint));

        vm.prank(member1);
        uint256 proposalId = submit.submitNewProposal(
            address(token),
            1,
            ProposalBody({
                title: "Rejected vote",
                details: "",
                executor: address(executor),
                executorMode: ExecutorMode.Callback,
                creationData: ""
            }),
            "",
            round
        );

        uint256[] memory proposalIds = new uint256[](1);
        proposalIds[0] = proposalId;
        uint256[] memory voteAmounts = new uint256[](1);
        voteAmounts[0] = 100;
        bytes[] memory voteData = new bytes[](1);
        voteData[0] = hex"05";

        executor.setFailurePoint(CallbackExecutor.FailurePoint.Vote);
        vm.prank(member1);
        vm.expectRevert(abi.encodeWithSelector(CallbackExecutor.VoteCallbackRejected.selector));
        vote.vote(address(token), 1, proposalIds, voteAmounts, voteData, round);

        assertEq(vote.totalVoteAmount(address(token), round), 0, "failed vote total rolled back");
        assertEq(
            vote.voteAmountByProposalId(address(token), round, proposalId),
            0,
            "failed proposal vote rolled back"
        );
        (, uint256 votedCount) = vote.votedProposalIds(address(token), round, 0, 0, false);
        assertEq(votedCount, 0, "failed vote list rolled back");
        assertEq(mint.totalRewardReserved(address(token)), 0, "failed vote reservation rolled back");
        assertEq(mint.proposalReward(address(token), round), 0, "failed vote pool rolled back");
        assertEq(executor.voteCallCount(), 0, "failed vote callback state rolled back");

        executor.setFailurePoint(CallbackExecutor.FailurePoint.None);
        vm.prank(member1);
        vote.vote(address(token), 1, proposalIds, voteAmounts, voteData, round);
        assertEq(vote.totalVoteAmount(address(token), round), 100, "vote retry succeeds");
        assertEq(executor.voteCallCount(), 1, "vote retry reaches callback");
        assertTrue(mint.totalRewardReserved(address(token)) > 0, "vote retry reserves reward");
    }

    function _assertCallbackCall(
        CallbackExecutor.CallObservation memory call,
        address expectedCaller,
        address expectedToken,
        uint256 expectedRound,
        uint256 expectedProposalId,
        uint256 expectedMemberId,
        uint256 expectedAmount,
        bytes memory expectedData,
        string memory message
    ) internal pure {
        assertEq(call.caller, expectedCaller, string.concat(message, " caller"));
        assertEq(call.tokenAddress, expectedToken, string.concat(message, " token"));
        assertEq(call.round, expectedRound, string.concat(message, " round"));
        assertEq(call.proposalId, expectedProposalId, string.concat(message, " proposal id"));
        assertEq(call.memberId, expectedMemberId, string.concat(message, " member id"));
        assertEq(call.amount, expectedAmount, string.concat(message, " amount"));
        assertEq(call.data, expectedData, string.concat(message, " data"));
    }

    // ==================== Test 1: Full Governance Flow ====================

    /// @notice Test 1: Complete governance flow with mathematical model verification
    /// @dev Verifies rewards match independent calculations from TEST_MATH_MODEL.md
    function testRealIntegration_FullGovernanceFlow() public {
        // ========== Step 0: Advance past round 0 ==========
        vm.roll(block.number + BLOCKS_PAST_ROUND0);

        // ========== Step 1: Members stake liquidity ==========
        // Give members additional tokens for staking
        vm.prank(distributor);
        token.transfer(member1, TOKEN_TRANSFER_AMOUNT);
        vm.prank(distributor);
        token.transfer(member2, TOKEN_TRANSFER_AMOUNT);
        vm.prank(owner);
        rootToken.transfer(member1, TOKEN_TRANSFER_AMOUNT);
        vm.prank(owner);
        rootToken.transfer(member2, TOKEN_TRANSFER_AMOUNT);

        _stakeLiquidityForMembers(STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER2);

        // ========== Step 2: Submit proposal ==========
        address proposalExecutor = address(0x4001);
        vm.prank(member1);
        uint256 proposalId = submit.submitNewProposal(
            address(token),
            1,
            ProposalBody({
                title: "Proposal 1",
                details: "Description",
                executor: proposalExecutor,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            1
        );

        // ========== Step 3: Members vote ==========
        assertEq(token.MAX_SUPPLY(), 1000000, "Fixture max supply");
        assertEq(token.totalSupply(), 50000, "Fixture current supply");
        assertEq(mint.reservedAvailable(address(token)), 0, "No rewards reserved before first vote");
        uint256 expectedAvailable = token.MAX_SUPPLY() - token.totalSupply();
        uint256 expectedGovPool = expectedAvailable * ROUND_REWARD_GOV_RATIO / 1e18;
        uint256 expectedProposalPool = expectedAvailable * ROUND_REWARD_PROPOSAL_RATIO / 1e18;
        _voteInRound(1, proposalId, VOTE_AMOUNT_MEMBER1, VOTE_AMOUNT_MEMBER2);
        assertEq(vote.totalVoterBoost(address(token), phase.currentPhase()), 0, "Fixture has no voter boost");

        // ========== Step 4: Advance to next round ==========
        uint256 currentRound = phase.currentPhase();
        vm.roll(block.number + BLOCKS_PER_ROUND);
        uint256 nextRound = phase.currentPhase();
        assertTrue(nextRound > currentRound, "Round should have advanced");

        // ========== Step 5: Verify governance rewards ==========
        assertEq(mint.govReward(address(token), currentRound), expectedGovPool, "Governance pool frozen at first vote");
        _verifyGovRewardsWithMathModel(currentRound, expectedGovPool);

        // ========== Step 6: Verify proposal rewards ==========
        assertEq(mint.proposalReward(address(token), currentRound), expectedProposalPool, "Proposal pool frozen at first vote");
        _verifyProposalRewards(currentRound, proposalId, proposalExecutor, expectedProposalPool);
    }

    /// @notice Verify governance rewards against independent mathematical model
    struct GovRewardData {
        uint256 totalVoteAmount;
        uint256 totalBoost;
        uint256 member1Votes;
        uint256 member2Votes;
        uint256 member1Boost;
        uint256 member2Boost;
        uint256 actualVoteReward1;
        uint256 actualBoostReward1;
        uint256 actualVoteReward2;
        uint256 actualBoostReward2;
    }

    function _verifyGovRewardsWithMathModel(uint256 currentRound, uint256 expectedGovPool) internal {
        GovRewardData memory data;

        // Read actual contract state
        data.totalVoteAmount = vote.totalVoteAmount(address(token), currentRound);
        data.totalBoost = vote.totalVoterBoost(address(token), currentRound);
        data.member1Votes = vote.voteAmountByMemberId(address(token), currentRound, 1);
        data.member2Votes = vote.voteAmountByMemberId(address(token), currentRound, 2);
        data.member1Boost = vote.voterBoost(address(token), currentRound, 1);
        data.member2Boost = vote.voterBoost(address(token), currentRound, 2);

        // Read actual rewards from contract
        (data.actualVoteReward1, data.actualBoostReward1,) =
            mint.govRewardByMemberId(address(token), currentRound, 1);
        (data.actualVoteReward2, data.actualBoostReward2,) =
            mint.govRewardByMemberId(address(token), currentRound, 2);

        if (data.totalBoost == 0) {
            _verifyRewardsWithoutBoost(expectedGovPool, data);
        } else {
            _verifyRewardsWithBoost(expectedGovPool, data);
        }

        _claimAndVerifyTransfers(
            currentRound,
            data.actualVoteReward1, data.actualBoostReward1,
            data.actualVoteReward2, data.actualBoostReward2
        );
    }

    function _verifyRewardsWithoutBoost(uint256 expectedGovPool, GovRewardData memory data) internal pure {
        // Verify boost rewards are 0 when no boost exists
        assertEq(data.actualBoostReward1, 0, "Member1 boost reward must be 0 when totalBoost is 0");
        assertEq(data.actualBoostReward2, 0, "Member2 boost reward must be 0 when totalBoost is 0");

        assertEq(data.member1Votes, VOTE_AMOUNT_MEMBER1, "Member1 should have 100 votes");
        assertEq(data.member2Votes, VOTE_AMOUNT_MEMBER2, "Member2 should have 60 votes");
        assertEq(data.totalVoteAmount, VOTE_AMOUNT_MEMBER1 + VOTE_AMOUNT_MEMBER2, "Total should be 160 votes");

        uint256 expectedVoteReward1 = _calculateExpectedVoteReward(
            expectedGovPool, VOTE_AMOUNT_MEMBER1, VOTE_AMOUNT_MEMBER1 + VOTE_AMOUNT_MEMBER2
        );
        uint256 expectedVoteReward2 = _calculateExpectedVoteReward(
            expectedGovPool, VOTE_AMOUNT_MEMBER2, VOTE_AMOUNT_MEMBER1 + VOTE_AMOUNT_MEMBER2
        );
        assertEq(data.actualVoteReward1, expectedVoteReward1, "Member1 vote reward must match math model");
        assertEq(data.actualVoteReward2, expectedVoteReward2, "Member2 vote reward must match math model");
    }

    function _verifyRewardsWithBoost(uint256 govRewardAmount, GovRewardData memory data) internal pure {
        // Expected vote rewards
        uint256 expectedVoteReward1 = _calculateExpectedVoteReward(govRewardAmount, data.member1Votes, data.totalVoteAmount);
        uint256 expectedVoteReward2 = _calculateExpectedVoteReward(govRewardAmount, data.member2Votes, data.totalVoteAmount);

        // Expected boost rewards
        uint256 expectedBoostReward1 =
            _calculateExpectedBoostReward(govRewardAmount, data.member1Boost, data.totalBoost);
        uint256 expectedBoostReward2 =
            _calculateExpectedBoostReward(govRewardAmount, data.member2Boost, data.totalBoost);

        // Verify exact match with mathematical model
        assertEq(data.actualVoteReward1, expectedVoteReward1, "Member1 vote reward must match math model");
        assertEq(data.actualBoostReward1, expectedBoostReward1, "Member1 boost reward must match math model");

        assertEq(data.actualVoteReward2, expectedVoteReward2, "Member2 vote reward must match math model");
        assertEq(data.actualBoostReward2, expectedBoostReward2, "Member2 boost reward must match math model");

        // Verify voting ratio (100:60 = 5:3)
        assertEq(data.actualVoteReward1 * 3, data.actualVoteReward2 * 5, "Vote rewards must match 5:3 ratio");
    }

    function _claimAndVerifyTransfers(
        uint256 currentRound,
        uint256 actualVoteReward1,
        uint256 actualBoostReward1,
        uint256 actualVoteReward2,
        uint256 actualBoostReward2
    ) internal {
        // Claim and verify token transfers
        uint256 balanceBefore1 = token.balanceOf(member1);
        vm.prank(member1);
        mint.mintGovReward(address(token), currentRound, 1, member1);
        uint256 balanceAfter1 = token.balanceOf(member1);
        assertEq(balanceAfter1 - balanceBefore1, actualVoteReward1 + actualBoostReward1,
                 "Member1 must receive exact calculated rewards");

        uint256 balanceBefore2 = token.balanceOf(member2);
        vm.prank(member2);
        mint.mintGovReward(address(token), currentRound, 2, member2);
        uint256 balanceAfter2 = token.balanceOf(member2);
        assertEq(balanceAfter2 - balanceBefore2, actualVoteReward2 + actualBoostReward2,
                 "Member2 must receive exact calculated rewards");
    }

    /// @notice Verify proposal rewards
    function _verifyProposalRewards(
        uint256 currentRound, uint256 proposalId, address proposalExecutor, uint256 expectedReward
    ) internal {
        (uint256 proposalAmount,) = mint.proposalRewardSettlement(address(token), currentRound, proposalId);
        assertEq(proposalAmount, expectedReward, "Proposal reward must match math model");

        uint256 targetBalanceBefore = token.balanceOf(proposalExecutor);
        vm.prank(proposalExecutor);
        uint256 claimed = mint.mintProposalReward(address(token), currentRound, proposalId, proposalExecutor);
        uint256 targetBalanceAfter = token.balanceOf(proposalExecutor);

        assertEq(claimed, proposalAmount, "Claimed amount must match");
        assertEq(targetBalanceAfter - targetBalanceBefore, proposalAmount,
                 "Executor must receive exact proposal reward");

        assertTrue(mint.isProposalIdWithReward(address(token), currentRound, proposalId),
                   "Proposal with >5% votes must be eligible");
    }

    // ==================== Test 2: Multiple Rounds Progression ====================

    /// @notice Test 2: Multiple rounds with batch claiming and mathematical verification
    function testRealIntegration_MultipleRoundsProgression() public {
        vm.roll(block.number + BLOCKS_PAST_ROUND0);

        // Round 1: Give tokens and stake
        vm.prank(distributor);
        token.transfer(member1, TOKEN_TRANSFER_AMOUNT);
        vm.prank(distributor);
        token.transfer(member2, TOKEN_TRANSFER_AMOUNT);
        vm.prank(owner);
        rootToken.transfer(member1, TOKEN_TRANSFER_AMOUNT);
        vm.prank(owner);
        rootToken.transfer(member2, TOKEN_TRANSFER_AMOUNT);

        uint256 round1 = phase.currentPhase();
        _stakeLiquidityForMembers(STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER2);

        address proposalExecutor1 = address(0x2001);
        vm.prank(member1);
        uint256 proposalId1 = submit.submitNewProposal(
            address(token), 1,
            ProposalBody({
                title: "Proposal Round 1",
                details: "Test",
                executor: proposalExecutor1,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            round1
        );
        _voteInRound(round1, proposalId1, VOTE_AMOUNT_MEMBER1, VOTE_AMOUNT_MEMBER2);

        vm.roll(block.number + BLOCKS_PER_ROUND);
        uint256 round2 = phase.currentPhase();
        assertEq(round2, 2, "Must advance to round 2");

        // Round 2
        address proposalExecutor2 = address(0x2002);
        vm.prank(member1);
        uint256 proposalId2 = submit.submitNewProposal(
            address(token), 1,
            ProposalBody({
                title: "Proposal Round 2",
                details: "Test",
                executor: proposalExecutor2,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            round2
        );
        _voteInRound(round2, proposalId2, VOTE_AMOUNT_MEMBER1, VOTE_AMOUNT_MEMBER2);

        vm.roll(block.number + BLOCKS_PER_ROUND);
        uint256 round3 = phase.currentPhase();
        assertEq(round3, 3, "Must advance to round 3");

        // Round 3
        address proposalExecutor3 = address(0x2003);
        vm.prank(member1);
        uint256 proposalId3 = submit.submitNewProposal(
            address(token), 1,
            ProposalBody({
                title: "Proposal Round 3",
                details: "Test",
                executor: proposalExecutor3,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            round3
        );
        _voteInRound(round3, proposalId3, VOTE_AMOUNT_MEMBER1, VOTE_AMOUNT_MEMBER2);

        vm.roll(block.number + BLOCKS_PER_ROUND);
        uint256 round4 = phase.currentPhase();
        assertEq(round4, 4, "Must advance to round 4");

        // Batch claim and verify with mathematical model
        _batchClaimAndVerify(round1, round2, round3);

        // Verify proposal rewards
        vm.prank(proposalExecutor1);
        uint256 claimed1 = mint.mintProposalReward(address(token), round1, proposalId1, proposalExecutor1);
        assertTrue(claimed1 > 0, "Round 1 proposal must have rewards");

        vm.prank(proposalExecutor2);
        uint256 claimed2 = mint.mintProposalReward(address(token), round2, proposalId2, proposalExecutor2);
        assertTrue(claimed2 > 0, "Round 2 proposal must have rewards");

        vm.prank(proposalExecutor3);
        uint256 claimed3 = mint.mintProposalReward(address(token), round3, proposalId3, proposalExecutor3);
        assertTrue(claimed3 > 0, "Round 3 proposal must have rewards");
    }

    /// @notice Batch claim and verify against mathematical model
    function _batchClaimAndVerify(uint256 round1, uint256 round2, uint256 round3) internal {
        uint256[] memory rounds = new uint256[](3);
        rounds[0] = round1;
        rounds[1] = round2;
        rounds[2] = round3;

        // Batch claim
        uint256 balanceBefore1 = token.balanceOf(member1);
        vm.prank(member1);
        (uint256[] memory voteRewards1, uint256[] memory boostRewards1) = mint.mintGovRewards(address(token), rounds, 1, member1);
        uint256 balanceAfter1 = token.balanceOf(member1);
        uint256 actualTotal1 = balanceAfter1 - balanceBefore1;

        // Expected is sum of what mintGovRewards actually returned
        uint256 expectedTotal1 = voteRewards1[0] + boostRewards1[0] + voteRewards1[1] + boostRewards1[1] + voteRewards1[2] + boostRewards1[2];

        // Verify exact match
        assertEq(actualTotal1, expectedTotal1, "Batch rewards must equal sum of individual rewards");

        // Member2
        uint256 balanceBefore2 = token.balanceOf(member2);
        vm.prank(member2);
        (uint256[] memory voteRewards2, uint256[] memory boostRewards2) = mint.mintGovRewards(address(token), rounds, 2, member2);
        uint256 balanceAfter2 = token.balanceOf(member2);
        uint256 actualTotal2 = balanceAfter2 - balanceBefore2;

        // Expected is sum of what mintGovRewards actually returned
        uint256 expectedTotal2 = voteRewards2[0] + boostRewards2[0] + voteRewards2[1] + boostRewards2[1] + voteRewards2[2] + boostRewards2[2];

        assertEq(actualTotal2, expectedTotal2, "Member2 batch rewards must match calculation");

        // Verify member1 > member2 (100 vs 60 votes each round)
        assertTrue(actualTotal1 > actualTotal2, "Member1 must get more total rewards (100 > 60 votes)");
    }

    struct CrossRoundProposalData {
        uint256 testRound;
        uint256 round2;
        uint256 proposalId1;
        uint256 proposalId2;
        uint256 proposalId3;
        address proposalExecutor1;
        address proposalExecutor2;
        address proposalExecutor3;
        uint256 expectedGovPoolRound1;
        uint256 expectedProposalPoolRound1;
        uint256 expectedProposalPoolRound2;
    }

    /// @notice Test 3: Proposal eligibility and exact rewards across two rounds
    function testRealIntegration_ProposalRewardsAcrossRounds() public {
        vm.roll(block.number + BLOCKS_PAST_ROUND0);

        // Setup: Different stake amounts for precise vote control
        vm.prank(distributor);
        token.transfer(member1, TOKEN_TRANSFER_AMOUNT);
        vm.prank(distributor);
        token.transfer(member2, TOKEN_TRANSFER_AMOUNT);
        vm.prank(owner);
        rootToken.transfer(member1, TOKEN_TRANSFER_AMOUNT);
        vm.prank(owner);
        rootToken.transfer(member2, TOKEN_TRANSFER_AMOUNT);

        // Member1: 5000 tokens
        _approveBothTokens(member1, STAKE_AMOUNT_MEMBER1);
        vm.prank(member1);
        stake.stakeLiquidity(address(token), STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER1,
                            PROMISED_WAITING_PHASES, 1, type(uint256).max);

        // Member2: 9500 tokens for more voting power
        uint256 member2StakeAmount = 9500;
        _approveBothTokens(member2, member2StakeAmount);
        vm.prank(member2);
        stake.stakeLiquidity(address(token), member2StakeAmount, member2StakeAmount,
                            PROMISED_WAITING_PHASES, 2, type(uint256).max);

        CrossRoundProposalData memory data;
        data.testRound = phase.currentPhase();

        data.proposalExecutor1 = address(0x5001);
        data.proposalExecutor2 = address(0x5002);
        data.proposalExecutor3 = address(0x5003);
        uint256 expectedAvailable = token.MAX_SUPPLY() - token.totalSupply();
        assertEq(expectedAvailable, 950000, "Fixture initial supply headroom");
        assertEq(mint.reservedAvailable(address(token)), 0, "No rewards reserved before first vote");
        data.expectedGovPoolRound1 = expectedAvailable * ROUND_REWARD_GOV_RATIO / 1e18;
        data.expectedProposalPoolRound1 = expectedAvailable * ROUND_REWARD_PROPOSAL_RATIO / 1e18;
        data.expectedProposalPoolRound2 =
            (expectedAvailable - data.expectedGovPoolRound1 - data.expectedProposalPoolRound1)
            * ROUND_REWARD_PROPOSAL_RATIO / 1e18;

        _setupProposalsAndVotesRound1(data);
        assertEq(mint.govReward(address(token), data.testRound), data.expectedGovPoolRound1, "Round 1 governance pool");
        assertEq(mint.proposalReward(address(token), data.testRound), data.expectedProposalPoolRound1, "Round 1 proposal pool");
        assertEq(
            mint.reservedAvailable(address(token)),
            data.expectedGovPoolRound1 + data.expectedProposalPoolRound1,
            "Round 1 pools remain reserved before round 2"
        );
        _setupProposalsAndVotesRound2(data);
        assertEq(mint.proposalReward(address(token), data.round2), data.expectedProposalPoolRound2, "Round 2 proposal pool");
        _verifyRound1Eligibility(data);
        _verifyRound2Eligibility(data);
        _verifyAndClaimRewards(data);
    }

    function _setupProposalsAndVotesRound1(CrossRoundProposalData memory data) internal {
        vm.prank(member1);
        data.proposalId1 = submit.submitNewProposal(
            address(token), 1,
            ProposalBody({
                title: "Proposal 1 - 24 of 34 votes",
                details: "Round 1 eligible proposal",
                executor: data.proposalExecutor1,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            data.testRound
        );

        vm.prank(member2);
        data.proposalId2 = submit.submitNewProposal(
            address(token), 2,
            ProposalBody({
                title: "Proposal 2 - 10 of 34 votes",
                details: "Round 1 eligible proposal",
                executor: data.proposalExecutor2,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            data.testRound
        );

        // Vote on proposals in round 1 (testRound) BEFORE advancing blocks
        uint256[] memory proposalIdsRound1 = new uint256[](2);
        proposalIdsRound1[0] = data.proposalId1;
        proposalIdsRound1[1] = data.proposalId2;

        // Member1 votes in round 1: 12 to proposal1, 5 to proposal2
        uint256[] memory amounts1Round1 = new uint256[](2);
        amounts1Round1[0] = 12;
        amounts1Round1[1] = 5;
        vm.prank(member1);
        vote.vote(address(token), 1, proposalIdsRound1, amounts1Round1, new bytes[](0), data.testRound);

        // Member2 votes in round 1: 12 to proposal1, 5 to proposal2
        uint256[] memory amounts2Round1 = new uint256[](2);
        amounts2Round1[0] = 12;
        amounts2Round1[1] = 5;
        vm.prank(member2);
        vote.vote(address(token), 2, proposalIdsRound1, amounts2Round1, new bytes[](0), data.testRound);
    }

    function _setupProposalsAndVotesRound2(CrossRoundProposalData memory data) internal {
        // Note: Cannot submit proposal3 in the same round - Submit contract allows only one proposal per member per round
        // So we advance to next round for proposal3
        vm.roll(block.number + BLOCKS_PER_ROUND);
        data.round2 = phase.currentPhase();

        vm.prank(member1);
        data.proposalId3 = submit.submitNewProposal(
            address(token), 1,
            ProposalBody({
                title: "Proposal 3 - 446 of 446 votes",
                details: "Round 2 eligible proposal",
                executor: data.proposalExecutor3,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            data.round2
        );

        // Vote on proposal 3 in round 2 BEFORE advancing blocks
        uint256[] memory proposalIdsRound2 = new uint256[](1);
        proposalIdsRound2[0] = data.proposalId3;

        // Member1 votes in round 2: 83 to proposal3
        uint256[] memory amounts1Round2 = new uint256[](1);
        amounts1Round2[0] = 83;
        vm.prank(member1);
        vote.vote(address(token), 1, proposalIdsRound2, amounts1Round2, new bytes[](0), data.round2);

        // Member2 votes in round 2: 363 to proposal3
        uint256[] memory amounts2Round2 = new uint256[](1);
        amounts2Round2[0] = 363;
        vm.prank(member2);
        vote.vote(address(token), 2, proposalIdsRound2, amounts2Round2, new bytes[](0), data.round2);

        // Advance to round 3.
        vm.roll(block.number + BLOCKS_PER_ROUND);
    }

    function _verifyRound1Eligibility(CrossRoundProposalData memory data) internal view {
        // Verify vote counts for round 1
        uint256 totalVoteAmountR1 = vote.totalVoteAmount(address(token), data.testRound);
        assertEq(totalVoteAmountR1, 34, "Total votes round 1 must be 34 (12+12+5+5)");

        uint256 proposal1Votes = vote.voteAmountByProposalId(address(token), data.testRound, data.proposalId1);
        uint256 proposal2Votes = vote.voteAmountByProposalId(address(token), data.testRound, data.proposalId2);

        assertEq(proposal1Votes, 24, "Proposal 1 must have 24 votes");
        assertEq(proposal2Votes, 10, "Proposal 2 must have 10 votes");

        // Calculate minimum votes for round 1
        uint256 expectedMinVotesR1 = _calculateMinVotes(totalVoteAmountR1);
        assertEq(expectedMinVotesR1, 2, "Min votes round 1 must be 2 (ceil(34 * 0.05))");

        // Both proposals qualify in round 1 (24 > 2, 10 > 2)
        assertTrue(mint.isProposalIdWithReward(address(token), data.testRound, data.proposalId1),
                   "Proposal 1 with 24/34 (70.59%) must be eligible");
        assertTrue(mint.isProposalIdWithReward(address(token), data.testRound, data.proposalId2),
                   "Proposal 2 with 10/34 (29.41%) must be eligible");
    }

    function _verifyRound2Eligibility(CrossRoundProposalData memory data) internal view {
        // Verify vote counts for round 2
        uint256 totalVoteAmountR2 = vote.totalVoteAmount(address(token), data.round2);
        assertEq(totalVoteAmountR2, 446, "Total votes round 2 must be 446 (83+363)");

        uint256 proposal3Votes = vote.voteAmountByProposalId(address(token), data.round2, data.proposalId3);
        assertEq(proposal3Votes, 446, "Proposal 3 must have 446 votes");

        // Calculate minimum votes for round 2
        uint256 expectedMinVotesR2 = _calculateMinVotes(totalVoteAmountR2);
        assertEq(expectedMinVotesR2, 23, "Min votes round 2 must be 23 (ceil(446 * 0.05))");

        // Proposal 3 qualifies in round 2 (446 > 23)
        assertTrue(mint.isProposalIdWithReward(address(token), data.round2, data.proposalId3),
                   "Proposal 3 with 446/446 (100%) must be eligible");
    }

    function _verifyAndClaimRewards(CrossRoundProposalData memory data) internal {
        _verifyProposalRewards(
            data.testRound, data.proposalId1, data.proposalExecutor1,
            _calculateExpectedProposalReward(data.expectedProposalPoolRound1, 24, 34)
        );
        _verifyProposalRewards(
            data.testRound, data.proposalId2, data.proposalExecutor2,
            _calculateExpectedProposalReward(data.expectedProposalPoolRound1, 10, 34)
        );
        _verifyProposalRewards(
            data.round2, data.proposalId3, data.proposalExecutor3,
            _calculateExpectedProposalReward(data.expectedProposalPoolRound2, 446, 446)
        );
    }

    // ==================== Test 4: Error Scenarios ====================

    /// @notice Test 4: Error scenarios validation
    function testRealIntegration_ErrorScenarios() public {
        vm.roll(block.number + BLOCKS_PAST_ROUND0);
        uint256 round1 = phase.currentPhase();

        // Give tokens for staking
        vm.prank(distributor);
        token.transfer(member1, TOKEN_TRANSFER_AMOUNT);
        vm.prank(owner);
        rootToken.transfer(member1, TOKEN_TRANSFER_AMOUNT);

        _approveBothTokens(member1, STAKE_AMOUNT_MEMBER1);
        vm.prank(member1);
        stake.stakeLiquidity(address(token), STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER1,
                            PROMISED_WAITING_PHASES, 1, type(uint256).max);

        address proposalExecutor = address(0x6001);
        vm.prank(member1);
        uint256 proposalId = submit.submitNewProposal(
            address(token), 1,
            ProposalBody({
                title: "Error Test Proposal",
                details: "Testing errors",
                executor: proposalExecutor,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            round1
        );

        uint256[] memory proposalIds = new uint256[](1);
        proposalIds[0] = proposalId;
        uint256[] memory amounts = new uint256[](1);
        amounts[0] = VOTE_AMOUNT_MEMBER1;

        vm.prank(member1);
        vote.vote(address(token), 1, proposalIds, amounts, new bytes[](0), round1);

        // Advance to the next round.
        vm.roll(block.number + BLOCKS_PER_ROUND);

        // Error 1: Non-executor cannot claim proposal reward
        address wrongClaimer = address(0x7777);
        vm.prank(wrongClaimer);
        vm.expectRevert(
            abi.encodeWithSelector(IMintErrors.NotProposalExecutor.selector, wrongClaimer, proposalExecutor)
        );
        mint.mintProposalReward(address(token), round1, proposalId, wrongClaimer);

        // Correct executor can claim
        uint256 balBefore = token.balanceOf(proposalExecutor);
        vm.prank(proposalExecutor);
        uint256 claimed = mint.mintProposalReward(address(token), round1, proposalId, proposalExecutor);
        assertEq(token.balanceOf(proposalExecutor) - balBefore, claimed, "Executor must receive rewards");

        // Error 2: Non-owner cannot claim governance reward
        vm.prank(wrongClaimer);
        vm.expectRevert(abi.encodeWithSelector(IMintErrors.NotMemberOwner.selector, 1));
        mint.mintGovReward(address(token), round1, 1, wrongClaimer);

        // Correct owner can claim
        vm.prank(member1);
        mint.mintGovReward(address(token), round1, 1, member1);
        assertTrue(token.balanceOf(member1) > 0, "Member1 must receive rewards");

        // Error 3: Double claim protection
        vm.prank(proposalExecutor);
        vm.expectRevert(
            abi.encodeWithSelector(
                IMintErrors.ProposalRewardAlreadyMinted.selector, address(token), round1, proposalId
            )
        );
        mint.mintProposalReward(address(token), round1, proposalId, proposalExecutor);

        vm.prank(member1);
        vm.expectRevert(
            abi.encodeWithSelector(IMintErrors.MemberRewardAlreadyMinted.selector, address(token), round1, 1)
        );
        mint.mintGovReward(address(token), round1, 1, member1);
    }

    // ==================== Test 5: Unstake and Re-vote ====================

    struct UnstakeTestData {
        uint256 round1;
        uint256 round4;
        uint256 proposalId1;
        uint256 proposalId2;
        address proposalExecutor1;
        address proposalExecutor2;
    }

    /// @notice Test 5: Unstake and re-vote with reward verification
    function testRealIntegration_UnstakeAndReVote() public {
        vm.roll(block.number + BLOCKS_PAST_ROUND0);

        UnstakeTestData memory data;
        data.round1 = phase.currentPhase();

        // Setup tokens
        vm.prank(distributor);
        token.transfer(member1, 20000);
        vm.prank(owner);
        rootToken.transfer(member1, 20000);

        _setupRound1StakeAndVote(data);
        _unstakeAndAdvanceToRound4(data);
        _restakeAndVoteRound4(data);
        _verifyRewardsAfterRestake(data);
    }

    function _setupRound1StakeAndVote(UnstakeTestData memory data) internal {
        // Round 1: Stake 5000 tokens
        _approveBothTokens(member1, 20000);
        vm.prank(member1);
        stake.stakeLiquidity(address(token), STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER1,
                            PROMISED_WAITING_PHASES, 1, type(uint256).max);

        data.proposalExecutor1 = address(0x7001);
        vm.prank(member1);
        data.proposalId1 = submit.submitNewProposal(
            address(token), 1,
            ProposalBody({
                title: "Round 1 Proposal",
                details: "Test",
                executor: data.proposalExecutor1,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            data.round1
        );

        // Member1 votes in round 1
        uint256[] memory proposalIds1 = new uint256[](1);
        proposalIds1[0] = data.proposalId1;
        uint256[] memory amounts1 = new uint256[](1);
        amounts1[0] = VOTE_AMOUNT_MEMBER1;
        vm.prank(member1);
        vote.vote(address(token), 1, proposalIds1, amounts1, new bytes[](0), data.round1);
    }

    function _unstakeAndAdvanceToRound4(UnstakeTestData memory data) internal {
        // Advance to round 2
        vm.roll(block.number + BLOCKS_PER_ROUND);
        uint256 round2 = phase.currentPhase();
        assertEq(round2, 2, "Must be at round 2 after first advance");

        // Unstake all (request unstake in round 2)
        vm.prank(member1);
        stake.unstake(address(token), 1);

        // Requirement: round > unlockRequestPhase + promisedWaitingPhases
        // unlockRequestPhase = 2, promisedWaitingPhases = 1
        // Need: round > 2 + 1 = 3, so round must be at least 4
        vm.roll(1201 + BLOCKS_PER_ROUND);
        uint256 round3 = phase.currentPhase();
        assertEq(round3, 3, "Must be at round 3 after second advance");

        vm.roll(2201 + BLOCKS_PER_ROUND);
        data.round4 = phase.currentPhase();
        assertEq(data.round4, 4, "Must be at round 4 before withdraw");

        // Withdraw liquidity
        vm.prank(member1);
        stake.withdraw(address(token), 1, type(uint256).max);
    }

    function _restakeAndVoteRound4(UnstakeTestData memory data) internal {
        // Re-stake with less (3000 instead of 5000)
        vm.prank(member1);
        stake.stakeLiquidity(address(token), STAKE_AMOUNT_MEMBER2, STAKE_AMOUNT_MEMBER2,
                            PROMISED_WAITING_PHASES, 1, type(uint256).max);

        data.proposalExecutor2 = address(0x7002);
        vm.prank(member1);
        data.proposalId2 = submit.submitNewProposal(
            address(token), 1,
            ProposalBody({
                title: "Round 4 Proposal",
                details: "Test",
                executor: data.proposalExecutor2,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            data.round4
        );

        // Vote with less (60 instead of 100)
        uint256[] memory proposalIds2 = new uint256[](1);
        proposalIds2[0] = data.proposalId2;
        uint256[] memory amounts2 = new uint256[](1);
        amounts2[0] = VOTE_AMOUNT_MEMBER2;
        vm.prank(member1);
        vote.vote(address(token), 1, proposalIds2, amounts2, new bytes[](0), data.round4);

        // Advance to round 5
        vm.roll(3201 + BLOCKS_PER_ROUND);
        uint256 round5 = phase.currentPhase();
        assertEq(round5, 5, "Must be at round 5 before claiming rewards");
    }

    function _verifyRewardsAfterRestake(UnstakeTestData memory data) internal {
        // Claim both rounds and verify mathematically
        uint256 balBefore = token.balanceOf(member1);

        vm.prank(member1);
        (uint256 vr1, uint256 br1) = mint.mintGovReward(address(token), data.round1, 1, member1);
        uint256 round1Reward = vr1 + br1;

        vm.prank(member1);
        (uint256 vr2, uint256 br2) = mint.mintGovReward(address(token), data.round4, 1, member1);
        uint256 round4Reward = vr2 + br2;

        uint256 balAfter = token.balanceOf(member1);

        // Verify exact balance change
        assertEq(balAfter - balBefore, round1Reward + round4Reward, "Balance change must match sum of rewards");

        // Verify round1 > round4 (higher stake → more rewards)
        assertTrue(round1Reward > round4Reward,
                   "Round 1 reward (5000 stake, 100 votes) must exceed Round 4 reward (3000 stake, 60 votes)");

        // Verify vote amounts match expected
        uint256 r1Votes = vote.voteAmountByMemberId(address(token), data.round1, 1);
        uint256 r4Votes = vote.voteAmountByMemberId(address(token), data.round4, 1);
        assertEq(r1Votes, VOTE_AMOUNT_MEMBER1, "Round 1 must have 100 votes");
        assertEq(r4Votes, VOTE_AMOUNT_MEMBER2, "Round 4 must have 60 votes");
    }

    function testRealIntegration_UnstakeAfterCurrentRoundVoteKeepsVoteButBlocksRevote() public {
        vm.roll(block.number + BLOCKS_PAST_ROUND0);
        _stakeLiquidityForMembers(STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER2);

        vm.startPrank(member1);
        token.approve(address(stake), BOOST_AMOUNT);
        stake.stakeBoost(address(token), BOOST_AMOUNT, PROMISED_WAITING_PHASES, 1, type(uint256).max);
        vm.stopPrank();

        uint256 round = phase.currentPhase();
        uint256 boostBefore = stake.boostPower(address(token), round, 1);
        assertTrue(boostBefore > 0, "member1 has boost power before voting");

        vm.prank(member1);
        uint256 proposalId = submit.submitNewProposal(
            address(token),
            1,
            ProposalBody({
                title: "Same-round unlock",
                details: "Vote then unlock",
                executor: address(0x4a01),
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            round
        );

        uint256[] memory proposalIds = new uint256[](1);
        proposalIds[0] = proposalId;
        uint256[] memory voteAmounts = new uint256[](1);
        voteAmounts[0] = VOTE_AMOUNT_MEMBER1;
        vm.prank(member1);
        vote.vote(address(token), 1, proposalIds, voteAmounts, new bytes[](0), round);

        uint256 votesBefore = vote.voteAmountByMemberId(address(token), round, 1);
        assertEq(votesBefore, VOTE_AMOUNT_MEMBER1, "member1 vote is recorded");
        assertEq(vote.voterBoost(address(token), round, 1), boostBefore, "vote records the boost snapshot");
        assertEq(vote.totalVoteAmount(address(token), round), VOTE_AMOUNT_MEMBER1, "round vote total is recorded");
        assertEq(
            vote.voteAmountByProposalId(address(token), round, proposalId),
            VOTE_AMOUNT_MEMBER1,
            "proposal vote total is recorded"
        );

        vm.prank(member1);
        stake.unstake(address(token), 1);

        (, , , uint256 unlockRequestPhase, , ,) = stake.memberStake(address(token), 1);
        assertEq(unlockRequestPhase, round, "unlock marks the current round");
        assertEq(stake.govPower(address(token), round, 1), 0, "unlock clears current-round governance power");
        assertEq(stake.boostPower(address(token), round, 1), 0, "unlock clears current-round boost power");
        assertEq(vote.voteAmountByMemberId(address(token), round, 1), votesBefore, "cast vote is kept");
        assertEq(vote.voterBoost(address(token), round, 1), boostBefore, "vote boost snapshot is kept");
        assertEq(vote.totalVoteAmount(address(token), round), VOTE_AMOUNT_MEMBER1, "round vote total is kept");
        assertEq(
            vote.voteAmountByProposalId(address(token), round, proposalId),
            VOTE_AMOUNT_MEMBER1,
            "proposal vote total is kept"
        );
        assertEq(submit.proposalIdBySubmitterId(address(token), round, 1), proposalId, "submission is kept");

        vm.prank(member1);
        vm.expectRevert(abi.encodeWithSelector(IVoteErrors.ZeroGovPower.selector, address(token), 1));
        vote.vote(address(token), 1, proposalIds, voteAmounts, new bytes[](0), round);
    }

    // ==================== Test 6: Destroy Minted Proposal Reward ====================

    struct DestroyMintedTestData {
        uint256 round1;
        uint256 proposalId1;
        uint256 proposalId2;
        address proposalExecutor1;
        address proposalExecutor2;
    }

    /// @notice Test 6: Executor destroys its minted proposal reward after the round ends
    /// @dev Verifies burn settlement, availability restoration, and cross-proposal isolation
    function testRealIntegration_DestroyMintedProposalReward() public {
        vm.roll(block.number + BLOCKS_PAST_ROUND0);

        DestroyMintedTestData memory data;
        data.round1 = phase.currentPhase();

        _setupDestroyMintedStakes();
        _setupDestroyMintedProposals(data);
        uint256 destroyedShare = _settleThenDestroyProposal(data);
        _verifySiblingProposalUnaffected(data, destroyedShare);
    }

    function _setupDestroyMintedStakes() internal {
        vm.prank(distributor);
        token.transfer(member1, TOKEN_TRANSFER_AMOUNT);
        vm.prank(distributor);
        token.transfer(member2, TOKEN_TRANSFER_AMOUNT);
        vm.prank(owner);
        rootToken.transfer(member1, TOKEN_TRANSFER_AMOUNT);
        vm.prank(owner);
        rootToken.transfer(member2, TOKEN_TRANSFER_AMOUNT);

        _stakeLiquidityForMembers(STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER2);

        // Seed boost snapshots for both voters.
        vm.startPrank(member1);
        token.approve(address(stake), BOOST_AMOUNT);
        stake.stakeBoost(address(token), BOOST_AMOUNT, PROMISED_WAITING_PHASES, 1, type(uint256).max);
        vm.stopPrank();

        vm.startPrank(member2);
        token.approve(address(stake), BOOST_AMOUNT);
        stake.stakeBoost(address(token), BOOST_AMOUNT, PROMISED_WAITING_PHASES, 2, type(uint256).max);
        vm.stopPrank();
    }

    function _setupDestroyMintedProposals(DestroyMintedTestData memory data) internal {
        data.proposalExecutor1 = address(0xB001);
        data.proposalExecutor2 = address(0xB002);

        vm.prank(member1);
        data.proposalId1 = submit.submitNewProposal(
            address(token), 1,
            ProposalBody({
                title: "Burn Executor Proposal",
                details: "Burn settlement",
                executor: data.proposalExecutor1,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            data.round1
        );

        vm.prank(member2);
        data.proposalId2 = submit.submitNewProposal(
            address(token), 2,
            ProposalBody({
                title: "Sibling Proposal",
                details: "Remaining share",
                executor: data.proposalExecutor2,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            data.round1
        );

        // Member1 votes 100 on proposal 1, member2 votes 60 on proposal 2
        uint256[] memory proposalIds = new uint256[](1);
        uint256[] memory voteAmounts = new uint256[](1);

        proposalIds[0] = data.proposalId1;
        voteAmounts[0] = VOTE_AMOUNT_MEMBER1;
        vm.prank(member1);
        vote.vote(address(token), 1, proposalIds, voteAmounts, new bytes[](0), data.round1);

        proposalIds[0] = data.proposalId2;
        voteAmounts[0] = VOTE_AMOUNT_MEMBER2;
        vm.prank(member2);
        vote.vote(address(token), 2, proposalIds, voteAmounts, new bytes[](0), data.round1);
    }

    function _settleThenDestroyProposal(DestroyMintedTestData memory data) internal returns (uint256 settled) {
        vm.roll(block.number + BLOCKS_PER_ROUND);
        assertEq(phase.currentPhase(), data.round1 + 1, "Round must advance");

        // Non-executor callers cannot settle
        vm.prank(address(0xBAD));
        vm.expectRevert(
            abi.encodeWithSelector(
                IMintErrors.NotProposalExecutor.selector, address(0xBAD), data.proposalExecutor1
            )
        );
        mint.mintProposalReward(address(token), data.round1, data.proposalId1, data.proposalExecutor1);

        // The executor settles its reserved share to itself.
        uint256 totalSupplyBefore = token.totalSupply();
        vm.prank(data.proposalExecutor1);
        settled = mint.mintProposalReward(address(token), data.round1, data.proposalId1, data.proposalExecutor1);
        assertTrue(settled > 0, "Settled amount must be positive");
        assertEq(token.totalSupply(), totalSupplyBefore + settled, "Settlement mints to the recipient");
        assertEq(mint.totalRewardMinted(address(token)), settled, "Minted ledger");
        assertTrue(vote.totalVoterBoost(address(token), data.round1) > 0, "Boost snapshot recorded");

        // Settled amount matches the independent proposal-reward model
        uint256 expected = _calculateExpectedProposalReward(
            mint.proposalReward(address(token), data.round1),
            vote.voteAmountByProposalId(address(token), data.round1, data.proposalId1),
            vote.totalVoteAmount(address(token), data.round1)
        );
        assertEq(settled, expected, "Settlement must match math model");

        // No protocol path sends an unallocatable reward to the Executor (ADR-004). This check burns
        // an already-minted reward to confirm supply changes while Mint continues to count it as minted.
        uint256 availableAfterSettle = mint.rewardAvailable(address(token));
        vm.prank(data.proposalExecutor1);
        token.burn(settled);
        assertEq(token.totalSupply(), totalSupplyBefore, "Destroying restores supply");
        assertEq(mint.rewardAvailable(address(token)), availableAfterSettle + settled, "Share back in circulation");

        // Settled once: the frozen amount stays queryable and a repeat is rejected
        (uint256 frozenAmount, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(address(token), data.round1, data.proposalId1);
        assertEq(frozenAmount, settled, "Frozen amount after settlement");
        assertTrue(status == ProposalRewardStatus.Minted, "Proposal must be minted");

        vm.prank(data.proposalExecutor1);
        vm.expectRevert(
            abi.encodeWithSelector(
                IMintErrors.ProposalRewardAlreadyMinted.selector,
                address(token),
                data.round1,
                data.proposalId1
            )
        );
        mint.mintProposalReward(address(token), data.round1, data.proposalId1, data.proposalExecutor1);
    }

    function _verifySiblingProposalUnaffected(DestroyMintedTestData memory data, uint256 destroyedShare) internal {
        uint256 expectedSibling = _calculateExpectedProposalReward(
            mint.proposalReward(address(token), data.round1),
            vote.voteAmountByProposalId(address(token), data.round1, data.proposalId2),
            vote.totalVoteAmount(address(token), data.round1)
        );

        uint256 balanceBefore = token.balanceOf(data.proposalExecutor2);
        vm.prank(data.proposalExecutor2);
        uint256 claimed = mint.mintProposalReward(address(token), data.round1, data.proposalId2, data.proposalExecutor2);
        assertEq(claimed, expectedSibling, "Sibling share unchanged");
        assertEq(token.balanceOf(data.proposalExecutor2) - balanceBefore, expectedSibling, "Sibling exact transfer");

        // The destroyed proposal settled before its tokens were burned, so its share stays in the
        // minted ledger: the reservation is released through `totalRewardMinted`, not `totalRewardCancelled`.
        assertEq(mint.totalRewardMinted(address(token)), destroyedShare + expectedSibling, "Minted ledger");
        assertEq(
            mint.reservedAvailable(address(token)),
            mint.govReward(address(token), data.round1),
            "Only gov pool remains reserved"
        );
    }

    // ========================================
    // Launch Token Creation Flow
    // ========================================

    function testLaunchTokenCreation() external {
        // Move to Round 1 first (avoid staking at round 0)
        // Phase starts at block 100, phase 1 = blocks [100, 1100), phase 2 = blocks [1100, 2100)
        vm.roll(200);  // Round 1
        uint256 round1 = phase.currentPhase();
        assertEq(round1, 1, "Must be at round 1");

        // Approve tokens before staking
        vm.startPrank(member1);
        token.approve(address(stake), type(uint256).max);
        rootToken.approve(address(stake), type(uint256).max);

        // Round 1: Member 1 stakes, votes, and mints gov reward to earn launch credits
        stake.stakeLiquidity(address(token), STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER1,
                            PROMISED_WAITING_PHASES, 1, type(uint256).max);
        vm.stopPrank();

        address proposalExecutor1 = address(0x8001);
        vm.prank(member1);
        uint256 proposalId1 = submit.submitNewProposal(
            address(token), 1,
            ProposalBody({
                title: "Round 1 Proposal",
                details: "Test",
                executor: proposalExecutor1,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            round1
        );

        uint256[] memory proposalIds = new uint256[](1);
        proposalIds[0] = proposalId1;
        uint256[] memory votes = new uint256[](1);
        votes[0] = VOTE_AMOUNT_MEMBER1;

        vm.prank(member1);
        vote.vote(address(token), 1, proposalIds, votes, new bytes[](0), round1);

        // Move to Round 2 and mint gov reward
        // Phase 2 starts at block 1100 (ORIGIN_BLOCKS=100 + ORIGIN_PHASE_BLOCKS=1000)
        vm.roll(1100);
        vm.warp(block.timestamp + TIME_PER_ROUND);
        uint256 round2 = phase.currentPhase();
        assertEq(round2, 2, "Must be at round 2");

        vm.prank(member1);
        mint.mintGovReward(address(token), 1, 1, member1);

        uint256 launchCredits = launch.remainingLaunchCount(address(token), 1);
        assertTrue(launchCredits > 0, "Must earn launch credits from gov reward");

        // Launch a child token
        string memory childSymbol = "AAAA";
        vm.prank(member1);
        address childTokenAddress = launch.launchToken(
            childSymbol,
            address(token),
            1,
            member1,
            DistributorMode.NoCallback,
            ""
        );

        // Verify child token was created
        assertTrue(childTokenAddress != address(0), "Child token must be created");
        assertTrue(launch.isLOVE20Token(childTokenAddress), "Child must be registered LOVE20 token");

        // Verify parent-child relationship
        address parentOfChild = launch.parentToken(childTokenAddress);
        assertTrue(parentOfChild == address(token), "Parent token must match");

        // Verify symbol lookup
        address tokenBySymbol = launch.tokenAddressBySymbol(childSymbol);
        assertTrue(tokenBySymbol == childTokenAddress, "Symbol lookup must return child token");

        // Verify launch credit was consumed
        uint256 creditsAfter = launch.remainingLaunchCount(address(token), 1);
        assertEq(creditsAfter, launchCredits - 1, "Launch credit must be consumed");

        // Verify child token has correct initial supply
        ILOVE20Token childToken = ILOVE20Token(childTokenAddress);
        assertEq(childToken.balanceOf(member1), launch.LAUNCH_AMOUNT(), "Child token initial supply");
        assertEq(childToken.totalSupply(), launch.LAUNCH_AMOUNT(), "Child token total supply");
        assertEq(childToken.MAX_SUPPLY(), launch.MAX_SUPPLY(), "Child token max supply");

        // 首币的治理激励只写入首币自己的维度
        assertEq(launch.remainingLaunchCount(address(rootToken), 1), 0, "Root parent credits must stay zero");
        assertEq(launch.issuedLaunchCount(address(rootToken)), 0, "Root parent issued count must stay zero");
    }

    // ========================================
    // Fee Settlement
    // ========================================

    function testSettleFees() external {
        // Move to Round 1 first (avoid staking at round 0)
        vm.roll(block.number + BLOCKS_PER_ROUND);
        uint256 round1 = phase.currentPhase();
        assertEq(round1, 1, "Must be at round 1");

        // Approve tokens before staking
        vm.startPrank(member1);
        token.approve(address(stake), type(uint256).max);
        rootToken.approve(address(stake), type(uint256).max);
        stake.stakeLiquidity(address(token), STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER1,
                            PROMISED_WAITING_PHASES, 1, type(uint256).max);
        vm.stopPrank();

        vm.startPrank(member2);
        token.approve(address(stake), type(uint256).max);
        rootToken.approve(address(stake), type(uint256).max);
        stake.stakeLiquidity(address(token), STAKE_AMOUNT_MEMBER2, STAKE_AMOUNT_MEMBER2,
                            PROMISED_WAITING_PHASES, 2, type(uint256).max);
        vm.stopPrank();

        // Simulate trading fees accumulating in the pair
        address pair = stake.pairAddress(address(token));
        vm.startPrank(pair);
        token.transfer(pair, 100);
        rootToken.transfer(pair, 50);
        vm.stopPrank();

        // Settle fees
        uint256 totalBurnedBefore = stake.totalBurnedToken(address(token));
        uint256 parentBurnedBefore = stake.totalParentTokenBurned(address(token));

        stake.settleFees(address(token));

        uint256 totalBurnedAfter = stake.totalBurnedToken(address(token));
        uint256 parentBurnedAfter = stake.totalParentTokenBurned(address(token));

        // Verify fees were settled and burned
        assertTrue(totalBurnedAfter >= totalBurnedBefore, "Token burn must increase or stay same");
        assertTrue(parentBurnedAfter >= parentBurnedBefore, "Parent token burn must increase or stay same");
    }

    // ========================================
    // Merge Stake
    // ========================================

    function testMergeStake() external {
        // Move to Round 1 first (avoid staking at round 0)
        vm.roll(block.number + BLOCKS_PER_ROUND);
        uint256 round1 = phase.currentPhase();
        assertEq(round1, 1, "Must be at round 1");

        // Approve tokens before staking
        vm.startPrank(member1);
        token.approve(address(stake), type(uint256).max);
        rootToken.approve(address(stake), type(uint256).max);
        stake.stakeLiquidity(address(token), STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER1,
                            PROMISED_WAITING_PHASES, 1, type(uint256).max);
        vm.stopPrank();

        vm.startPrank(member2);
        token.approve(address(stake), type(uint256).max);
        rootToken.approve(address(stake), type(uint256).max);
        stake.stakeLiquidity(address(token), STAKE_AMOUNT_MEMBER2, STAKE_AMOUNT_MEMBER2,
                            PROMISED_WAITING_PHASES, 2, type(uint256).max);
        vm.stopPrank();

        // Query initial stake amounts
        (uint256 m1LiqBefore, uint256 m1BoostBefore,,,,,) = stake.memberStake(address(token), 1);
        (uint256 m2LiqBefore, uint256 m2BoostBefore,,,,,) = stake.memberStake(address(token), 2);

        assertTrue(m1LiqBefore > 0, "Member 1 must have liquidity shares");
        assertTrue(m2LiqBefore > 0, "Member 2 must have liquidity shares");

        // Merge Member 1's stake into Member 2
        vm.roll(block.number + (PROMISED_WAITING_PHASES + 1) * BLOCKS_PER_ROUND);
        vm.prank(member1);
        stake.mergeStake(address(token), 1, 2);

        // Verify source stake was cleared
        (uint256 m1LiqAfter, uint256 m1BoostAfter,,,,,) = stake.memberStake(address(token), 1);
        assertEq(m1LiqAfter, 0, "Source liquidity must be zero");
        assertEq(m1BoostAfter, 0, "Source boost must be zero");

        // Verify target stake increased
        (uint256 m2LiqAfter, uint256 m2BoostAfter,,,,,) = stake.memberStake(address(token), 2);
        assertEq(m2LiqAfter, m2LiqBefore + m1LiqBefore, "Target liquidity must increase");
        assertEq(m2BoostAfter, m2BoostBefore + m1BoostBefore, "Target boost must increase");
    }

    // ========================================
    // Phase Sync
    // ========================================

    function testPhaseSync() external {
        uint256 phaseBefore = phase.currentPhase();

        // Move forward in time and blocks significantly
        vm.roll(block.number + 5000);
        vm.warp(block.timestamp + 10000);

        // Sync phase
        (bool adjusted, uint256 newPhaseBlocks) = phase.sync();

        uint256 phaseAfter = phase.currentPhase();

        // Phase must have progressed
        assertTrue(phaseAfter > phaseBefore, "Phase must progress after sync");

        // Check if adjustment was made
        if (adjusted) {
            assertTrue(newPhaseBlocks > 0, "New phase blocks must be positive if adjusted");
        }
    }

    // ========================================
    // Token Burn
    // ========================================

    function testTokenBurn() external {
        // Member 1 has initial token balance
        uint256 balanceBefore = token.balanceOf(member1);
        uint256 burnAmount = 100;

        assertTrue(balanceBefore >= burnAmount, "Must have enough tokens to burn");

        uint256 totalSupplyBefore = token.totalSupply();

        // Burn tokens
        vm.prank(member1);
        token.burn(burnAmount);

        uint256 balanceAfter = token.balanceOf(member1);
        uint256 totalSupplyAfter = token.totalSupply();

        assertEq(balanceAfter, balanceBefore - burnAmount, "Balance must decrease by burn amount");
        assertEq(totalSupplyAfter, totalSupplyBefore - burnAmount, "Total supply must decrease by burn amount");
    }

    // ========================================
    // Proposal Resubmission
    // ========================================

    function testProposalResubmission() external {
        // Move to Round 1 first (avoid staking at round 0)
        // Phase starts at block 100, phase 1 = blocks [100, 1100), phase 2 = blocks [1100, 2100)
        vm.roll(200);  // Round 1
        uint256 round1 = phase.currentPhase();
        assertEq(round1, 1, "Must be at round 1");

        // Approve tokens before staking
        vm.startPrank(member1);
        token.approve(address(stake), type(uint256).max);
        rootToken.approve(address(stake), type(uint256).max);

        // Round 1: Member 1 stakes and submits a proposal
        stake.stakeLiquidity(address(token), STAKE_AMOUNT_MEMBER1, STAKE_AMOUNT_MEMBER1,
                            PROMISED_WAITING_PHASES, 1, type(uint256).max);
        vm.stopPrank();

        address proposalExecutor1 = address(0x9001);
        vm.prank(member1);
        uint256 proposalId = submit.submitNewProposal(
            address(token), 1,
            ProposalBody({
                title: "Resubmit Test Proposal",
                details: "Testing resubmission across rounds",
                executor: proposalExecutor1,
                executorMode: ExecutorMode.NoCallback,
                creationData: ""
            }),
            "",
            round1
        );

        assertTrue(submit.isSubmitted(address(token), 1, proposalId), "Proposal must be submitted in round 1");

        // Move to Round 2
        vm.roll(1100);  // Phase 2 starts at block 1100
        vm.warp(block.timestamp + TIME_PER_ROUND);
        uint256 round2 = phase.currentPhase();
        assertEq(round2, 2, "Must be at round 2");

        // Member 1 resubmits the same proposal in Round 2
        vm.prank(member1);
        submit.submit(address(token), 1, proposalId, "", round2);

        assertTrue(submit.isSubmitted(address(token), 2, proposalId), "Proposal must be submitted in round 2");
        assertEq(submit.proposalIdBySubmitterId(address(token), 2, 1), proposalId, "Lookup must return proposal ID");

        // Move to Round 3
        vm.roll(2100);  // Phase 3 starts at block 2100
        vm.warp(block.timestamp + TIME_PER_ROUND);
        uint256 round3 = phase.currentPhase();
        assertEq(round3, 3, "Must be at round 3");

        // Member 1 resubmits again in Round 3
        vm.prank(member1);
        submit.submit(address(token), 1, proposalId, "", round3);

        assertTrue(submit.isSubmitted(address(token), 3, proposalId), "Proposal must be submitted in round 3");
    }
}

contract NoCallbackExecutor is IProposalExecutor {
    IMint private immutable _mint;
    uint256 public callbackCount;

    constructor(address mintAddress) {
        _mint = IMint(mintAddress);
    }

    function settle(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        address recipient
    ) external returns (uint256 amount) {
        return _mint.mintProposalReward(tokenAddress, round, proposalId, recipient);
    }

    function onProposalCreated(address, uint256, bytes calldata) external {
        callbackCount += 1;
    }

    function onProposalSubmitted(address, uint256, uint256, uint256, bytes calldata) external {
        callbackCount += 1;
    }

    function onProposalVoted(address, uint256, uint256, uint256, uint256, bytes calldata) external {
        callbackCount += 1;
    }
}

contract CallbackExecutor is IProposalExecutor {
    enum FailurePoint {
        None,
        Create,
        Submit,
        Vote
    }

    struct CallObservation {
        address caller;
        address tokenAddress;
        uint256 round;
        uint256 proposalId;
        uint256 memberId;
        uint256 amount;
        bytes data;
    }

    error CreateCallbackRejected();
    error SubmitCallbackRejected();
    error VoteCallbackRejected();

    IMint private immutable _mint;
    FailurePoint private _failurePoint;

    uint256 public createCallCount;
    uint256 public submitCallCount;
    uint256 public voteCallCount;

    CallObservation private _createdCall;
    CallObservation private _firstSubmittedCall;
    CallObservation private _latestSubmittedCall;
    CallObservation private _votedCall;

    constructor(address mintAddress) {
        _mint = IMint(mintAddress);
    }

    function setFailurePoint(FailurePoint failurePoint) external {
        _failurePoint = failurePoint;
    }

    function settle(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        address recipient
    ) external returns (uint256 amount) {
        return _mint.mintProposalReward(tokenAddress, round, proposalId, recipient);
    }

    function createdCall() external view returns (CallObservation memory) {
        return _createdCall;
    }

    function firstSubmittedCall() external view returns (CallObservation memory) {
        return _firstSubmittedCall;
    }

    function latestSubmittedCall() external view returns (CallObservation memory) {
        return _latestSubmittedCall;
    }

    function votedCall() external view returns (CallObservation memory) {
        return _votedCall;
    }

    function onProposalCreated(
        address tokenAddress,
        uint256 proposalId,
        bytes calldata creationData
    ) external {
        createCallCount += 1;
        _createdCall = CallObservation({
            caller: msg.sender,
            tokenAddress: tokenAddress,
            round: 0,
            proposalId: proposalId,
            memberId: 0,
            amount: 0,
            data: creationData
        });
        if (_failurePoint == FailurePoint.Create) revert CreateCallbackRejected();
    }

    function onProposalSubmitted(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        uint256 submitterId,
        bytes calldata submitData
    ) external {
        CallObservation memory call = CallObservation({
            caller: msg.sender,
            tokenAddress: tokenAddress,
            round: round,
            proposalId: proposalId,
            memberId: submitterId,
            amount: 0,
            data: submitData
        });
        submitCallCount += 1;
        if (submitCallCount == 1) {
            _firstSubmittedCall = call;
        }
        _latestSubmittedCall = call;
        if (_failurePoint == FailurePoint.Submit) revert SubmitCallbackRejected();
    }

    function onProposalVoted(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        uint256 voterId,
        uint256 voteAmount,
        bytes calldata voteData
    ) external {
        voteCallCount += 1;
        _votedCall = CallObservation({
            caller: msg.sender,
            tokenAddress: tokenAddress,
            round: round,
            proposalId: proposalId,
            memberId: voterId,
            amount: voteAmount,
            data: voteData
        });
        if (_failurePoint == FailurePoint.Vote) revert VoteCallbackRejected();
    }
}

// ========== Mock External Dependencies ==========

contract MockUniswapV2Factory {
    mapping(address => mapping(address => address)) public getPair;

    function createPair(address tokenA, address tokenB) external returns (address pair) {
        pair = address(new MockUniswapV2Pair(tokenA, tokenB));
        getPair[tokenA][tokenB] = pair;
        getPair[tokenB][tokenA] = pair;
    }
}

contract MockUniswapV2Pair {
    address public token0;
    address public token1;
    uint112 private reserve0;
    uint112 private reserve1;
    uint32 private blockTimestampLast;
    uint256 private _totalSupply;
    mapping(address => uint256) private _balances;

    constructor(address _token0, address _token1) {
        token0 = _token0;
        token1 = _token1;
    }

    function getReserves() external view returns (uint112 _reserve0, uint112 _reserve1, uint32 _blockTimestampLast) {
        return (reserve0, reserve1, blockTimestampLast);
    }

    function totalSupply() external view returns (uint256) {
        return _totalSupply;
    }

    function mint(address to) external returns (uint256 liquidity) {
        liquidity = 1000;
        _totalSupply += liquidity;
        _balances[to] += liquidity;
        reserve0 = 5000;
        reserve1 = 5000;
        blockTimestampLast = uint32(block.timestamp);
        return liquidity;
    }

    function burn(address to) external returns (uint256 amount0, uint256 amount1) {
        amount0 = 5000;
        amount1 = 5000;
        _totalSupply = 0;
        reserve0 = 0;
        reserve1 = 0;
        LOVE20Token(token0).transfer(to, amount0);
        LOVE20Token(token1).transfer(to, amount1);
        return (amount0, amount1);
    }

    function setReserves(uint112 _reserve0, uint112 _reserve1) external {
        reserve0 = _reserve0;
        reserve1 = _reserve1;
        blockTimestampLast = uint32(block.timestamp);
    }

    function setTotalSupply(uint256 supply) external {
        _totalSupply = supply;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _balances[msg.sender] -= amount;
        _balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }
}

contract MockUniswapV2Router {
    function addLiquidity(
        address, address, uint256, uint256, uint256, uint256, address, uint256
    ) external pure returns (uint256, uint256, uint256) {
        return (0, 0, 0);
    }

    function removeLiquidity(
        address, address, uint256, uint256, uint256, address, uint256
    ) external pure returns (uint256, uint256) {
        return (0, 0);
    }
}
