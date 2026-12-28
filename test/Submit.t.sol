// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Submit} from "../src/Submit.sol";
import {Phase} from "../src/Phase.sol";
import {IPhase} from "../src/interfaces/IPhase.sol";
import {IStakeErrors} from "../src/interfaces/IStake.sol";
import {ISubmitErrors, ProposalBody, ProposalInfo, SubmitInfo, ExecutorMode} from "../src/interfaces/ISubmit.sol";

import {Vm} from "@forge-std/Vm.sol";

/// @notice Stake stand-in for the two reads Submit performs.
/// @dev Load-bearing: an explicit per-round record must win over the `_default*` baseline and a
///      not-yet-started round must revert. If either rule is dropped, the round-scoping tests stop
///      proving anything while still passing.
contract MockStake {
    address public PHASE_ADDRESS;

    mapping(address => mapping(uint256 => uint256)) private _defaultGovPower; // token => member => govPowerAmount
    mapping(address => uint256) private _defaultTotalGovPower; // token => govPowerAmount
    mapping(address => mapping(uint256 => mapping(uint256 => uint256))) private _govPowerByRound; // token => round => member => govPowerAmount
    mapping(address => mapping(uint256 => uint256)) private _totalGovPowerByRound; // token => round => govPowerAmount
    mapping(address => mapping(uint256 => mapping(uint256 => bool))) private _govPowerRecorded; // token => round => member
    mapping(address => mapping(uint256 => bool)) private _totalGovPowerRecorded; // token => round

    constructor(address phaseAddress) {
        PHASE_ADDRESS = phaseAddress;
    }

    function setGovPower(address token, uint256 memberId, uint256 govPowerAmount) external {
        _defaultGovPower[token][memberId] = govPowerAmount;
    }

    function setTotalGovPower(address token, uint256 govPowerAmount) external {
        _defaultTotalGovPower[token] = govPowerAmount;
    }

    function setGovPowerAtRound(address token, uint256 round, uint256 memberId, uint256 govPowerAmount) external {
        _govPowerByRound[token][round][memberId] = govPowerAmount;
        _govPowerRecorded[token][round][memberId] = true;
    }

    function setTotalGovPowerAtRound(address token, uint256 round, uint256 govPowerAmount) external {
        _totalGovPowerByRound[token][round] = govPowerAmount;
        _totalGovPowerRecorded[token][round] = true;
    }

    function govPower(address token, uint256 round, uint256 memberId) external view returns (uint256) {
        _checkRoundStarted(round);
        if (_govPowerRecorded[token][round][memberId]) {
            return _govPowerByRound[token][round][memberId];
        }
        return _defaultGovPower[token][memberId];
    }

    function totalGovPower(address token, uint256 round) external view returns (uint256) {
        _checkRoundStarted(round);
        if (_totalGovPowerRecorded[token][round]) {
            return _totalGovPowerByRound[token][round];
        }
        return _defaultTotalGovPower[token];
    }

    function _checkRoundStarted(uint256 round) private view {
        uint256 currentRound = IPhase(PHASE_ADDRESS).currentPhase();
        if (round > currentRound) revert IStakeErrors.RoundNotStarted(round, currentRound);
    }
}

contract MockMemberNFT {
    mapping(uint256 => address) private _owners;

    function setOwner(uint256 tokenId, address owner) external {
        _owners[tokenId] = owner;
    }

    function ownerOf(uint256 tokenId) external view returns (address) {
        return _owners[tokenId];
    }
}

contract MockExecutor {
    error SubmissionRejected();

    uint256 public lastCreatedProposalId;
    uint256 public lastSubmittedProposalId;
    uint256 public lastSubmitterId;
    uint256 public lastSubmittedRound;
    address public lastTokenAddress;
    bytes public lastCreationData;
    bytes public lastSubmitData;
    bool public rejectSubmission;
    mapping(address => mapping(uint256 => bool)) private _created;

    function setRejectSubmission(bool value) external {
        rejectSubmission = value;
    }

    function onProposalCreated(address tokenAddress, uint256 proposalId, bytes calldata creationData) external {
        lastTokenAddress = tokenAddress;
        lastCreatedProposalId = proposalId;
        lastCreationData = creationData;
        _created[tokenAddress][proposalId] = true;
    }

    function onProposalSubmitted(
        address tokenAddress,
        uint256 round,
        uint256 proposalId,
        uint256 submitterId,
        bytes calldata submitData
    ) external {
        if (rejectSubmission) revert SubmissionRejected();
        require(_created[tokenAddress][proposalId], "create must precede submit");
        lastTokenAddress = tokenAddress;
        lastSubmittedRound = round;
        lastSubmittedProposalId = proposalId;
        lastSubmitterId = submitterId;
        lastSubmitData = submitData;
    }
}

contract CreatedRoundObserver {
    Submit public immutable SUBMIT;

    uint256 public createdRoundObserved;
    uint256 public submittedRoundObserved;

    constructor(address submitAddress) {
        SUBMIT = Submit(submitAddress);
    }

    function onProposalCreated(
        address tokenAddress,
        uint256 proposalId,
        bytes calldata
    ) external {
        createdRoundObserved = SUBMIT.proposalCreatedRound(tokenAddress, proposalId);
    }

    function onProposalSubmitted(
        address tokenAddress,
        uint256,
        uint256 proposalId,
        uint256,
        bytes calldata
    ) external {
        submittedRoundObserved = SUBMIT.proposalCreatedRound(tokenAddress, proposalId);
    }
}

/// @notice Malicious executor: burns every unit of gas its create callback receives.
/// @dev Load-bearing: the outer call can only fail. Without a callback the same call succeeds,
///      so this fixture proves the callback (not the setup) is what reverts the whole call.
contract GasBurningExecutor {
    uint256 public spinSeed;

    function onProposalCreated(address, uint256, bytes calldata) external {
        while (true) {
            spinSeed += 1;
        }
    }

    function onProposalSubmitted(address, uint256, uint256, uint256, bytes calldata) external {}

    function onProposalVoted(address, uint256, uint256, uint256, uint256, bytes calldata) external {}
}

/// @notice Executor that owns a member and re-enters `Submit.submit` from its create callback.
/// @dev Load-bearing: it owns `MEMBER_ID`, so the re-entry passes the owner gate and reaches the
///      round-quota check; an executor without the member would only prove the owner gate.
contract ReenteringSubmitter {
    Submit public immutable SUBMIT;
    address public immutable TOKEN;
    uint256 public immutable MEMBER_ID;
    uint256 public immutable REENTER_PROPOSAL_ID;

    bool public armed;
    bool public reentered;
    bytes public reentryRevertData;

    constructor(address submitAddress, address tokenAddress, uint256 memberId, uint256 reenterProposalId) {
        SUBMIT = Submit(submitAddress);
        TOKEN = tokenAddress;
        MEMBER_ID = memberId;
        REENTER_PROPOSAL_ID = reenterProposalId;
    }

    function arm() external {
        armed = true;
    }

    function submitNewProposal(ProposalBody calldata proposalBody) external returns (uint256) {
        return SUBMIT.submitNewProposal(TOKEN, MEMBER_ID, proposalBody, "", SUBMIT.currentRound());
    }

    function onProposalCreated(address, uint256, bytes calldata) external {
        if (!armed) return;
        armed = false;
        reentered = true;
        try SUBMIT.submit(TOKEN, MEMBER_ID, REENTER_PROPOSAL_ID, "", SUBMIT.currentRound()) {} catch (bytes memory reason) {
            reentryRevertData = reason;
        }
    }

    function onProposalSubmitted(address, uint256, uint256, uint256, bytes calldata) external {}

    function onProposalVoted(address, uint256, uint256, uint256, uint256, bytes calldata) external {}
}

contract SubmitTest {
    event ReadGasMeasured(
        string metric,
        uint256 gasUsed
    );

    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant TOKEN = address(0xBEEF);
    address private constant TOKEN2 = address(0xCAFE);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    Phase private phase;
    Submit private submit;
    MockStake private stake;
    MockMemberNFT private memberNFT;

    function setUp() public {
        vm.roll(100);
        vm.warp(1000);
        phase = new Phase(100, 100, 1000, 1e17, 10);
        stake = new MockStake(address(phase));
        memberNFT = new MockMemberNFT();
        submit = new Submit(address(phase), address(stake), address(memberNFT), 1e16);

        // Setup default member ownership and governance power
        memberNFT.setOwner(1, address(this));
        memberNFT.setOwner(2, ALICE);
        memberNFT.setOwner(3, BOB);
        stake.setGovPower(TOKEN, 1, 100);
        stake.setTotalGovPower(TOKEN, 1000);
    }

    // ============ Constructor Tests ============

    function testConstructorWiresDependencies() external view {
        require(submit.PHASE_ADDRESS() == address(phase), "wrong phase");
        require(submit.STAKE_ADDRESS() == address(stake), "wrong stake");
        require(submit.MEMBER_NFT_ADDRESS() == address(memberNFT), "wrong memberNFT");
        require(submit.SUBMIT_MIN_RATIO() == 1e16, "wrong threshold");
    }

    // ============ Permission Tests ============

    function testCanSubmitWithSufficientGovPower() external view {
        require(submit.canSubmit(TOKEN, 1), "should be able to submit");
    }

    function testCannotSubmitWithInsufficientGovPower() external {
        stake.setGovPower(TOKEN, 1, 9);
        require(!submit.canSubmit(TOKEN, 1), "should not be able to submit");
    }

    function testCannotSubmitWithZeroTotalGovPower() external {
        stake.setTotalGovPower(TOKEN, 0);
        require(!submit.canSubmit(TOKEN, 1), "should not submit with zero global");
    }

    function testCannotSubmitWithZeroMemberGovPower() external {
        stake.setGovPower(TOKEN, 1, 0);
        require(!submit.canSubmit(TOKEN, 1), "should not submit with zero valid");
    }

    function testCanSubmitExactThreshold() external {
        stake.setGovPower(TOKEN, 1, 10);
        require(submit.canSubmit(TOKEN, 1), "should submit at exact threshold");
    }

    function testCeilThresholdRoundsUpAgainstPartialVote() external {
        stake.setTotalGovPower(TOKEN, 1001);
        stake.setGovPower(TOKEN, 1, 10);
        require(!submit.canSubmit(TOKEN, 1), "10/1001 below the ceil threshold 11");

        stake.setGovPower(TOKEN, 1, 11);
        require(submit.canSubmit(TOKEN, 1), "11/1001 reaches the ceil threshold");
    }

    // ============ Round Scoping Tests ============

    function testSubmissionRequiresTheSignedRoundForBothEntryPoints() external {
        ProposalBody memory body = ProposalBody("round", "", ALICE, ExecutorMode.NoCallback, "");
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);
        vm.roll(200);
        uint256[3] memory mismatches = [uint256(0), 1, 3];
        for (uint256 i = 0; i < mismatches.length; i++) {
            uint256 expected = mismatches[i];
            bytes memory reason = abi.encodeWithSelector(ISubmitErrors.RoundNotCurrent.selector, expected, 2);
            vm.expectRevert(reason);
            submit.submitNewProposal(TOKEN, 1, body, "", expected);
            vm.expectRevert(reason);
            submit.submit(TOKEN, 1, proposalId, "", expected);
        }
        (, uint256 count) = submit.proposalIds(TOKEN, 0, 0, false);
        require(count == 1 && !submit.isSubmitted(TOKEN, 2, proposalId), "no creation or submission");
        submit.submit(TOKEN, 1, proposalId, "", 2);
        require(submit.isSubmitted(TOKEN, 2, proposalId), "submission quota available");
    }

    function testSubmitPowerIsReadFromTheCurrentRoundOnly() external {
        uint256 roundOne = phase.currentPhase();
        require(roundOne == 1, "fixture starts in round 1");

        stake.setGovPowerAtRound(TOKEN, roundOne, 1, 100);
        stake.setTotalGovPowerAtRound(TOKEN, roundOne, 1000);
        require(submit.canSubmit(TOKEN, 1), "round 1 has enough weight");

        vm.roll(200);
        uint256 roundTwo = phase.currentPhase();
        require(roundTwo == roundOne + 1, "phase advanced");

        stake.setGovPowerAtRound(TOKEN, roundTwo, 1, 9);
        stake.setTotalGovPowerAtRound(TOKEN, roundTwo, 1000);
        require(!submit.canSubmit(TOKEN, 1), "round 1 weight must not carry into round 2");

        stake.setGovPowerAtRound(TOKEN, roundOne, 1, 9);
        stake.setGovPowerAtRound(TOKEN, roundTwo, 1, 100);
        require(submit.canSubmit(TOKEN, 1), "round 2 weight must be used");

        require(stake.govPower(TOKEN, roundOne, 1) == 9, "round 1 record must stay");
        require(stake.govPower(TOKEN, roundTwo, 1) == 100, "round 2 record must stay");
    }

    function testStakeStandInRejectsFutureRounds() external {
        uint256 currentRound = phase.currentPhase();
        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.RoundNotStarted.selector, currentRound + 1, currentRound));
        stake.govPower(TOKEN, currentRound + 1, 1);

        vm.expectRevert(abi.encodeWithSelector(IStakeErrors.RoundNotStarted.selector, currentRound + 1, currentRound));
        stake.totalGovPower(TOKEN, currentRound + 1);
    }

    // ============ Proposal Creation Tests ============

    function testSubmitNewProposalSuccess() external {
        ProposalBody memory body = ProposalBody({
            title: "Test Proposal",
            details: "Detailed description",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);
        require(proposalId == 1, "wrong proposal id");
        require(submit.isSubmitted(TOKEN, 1, proposalId), "not submitted");
        require(submit.proposalCreatedRound(TOKEN, proposalId) == 1, "wrong created round");
    }

    function testSubmitNewProposalWithCallback() external {
        MockExecutor executor = new MockExecutor();
        ProposalBody memory body = ProposalBody({
            title: "Callback Proposal",
            details: "With callback",
            executor: address(executor),
            executorMode: ExecutorMode.Callback,
            creationData: hex"010203"
        });
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, hex"04", 1);
        require(executor.lastCreatedProposalId() == proposalId, "callback not called on create");
        require(executor.lastSubmittedProposalId() == proposalId, "callback not called on submit");
        require(executor.lastSubmitterId() == 1, "wrong submitter in callback");
        require(executor.lastSubmittedRound() == 1, "wrong first submission round");
        require(keccak256(executor.lastCreationData()) == keccak256(hex"010203"), "creation data");
        require(keccak256(executor.lastSubmitData()) == keccak256(hex"04"), "first submission data");
        require(submit.proposalCreatedRound(TOKEN, proposalId) == 1, "wrong created round");

        vm.roll(200);
        stake.setGovPower(TOKEN, 2, 100);
        vm.prank(ALICE);
        submit.submit(TOKEN, 2, proposalId, hex"050607", 2);
        require(executor.lastSubmittedRound() == 2, "wrong later submission round");
        require(executor.lastSubmitterId() == 2, "wrong later submitter");
        require(keccak256(executor.lastCreationData()) == keccak256(hex"010203"), "original creation data");
        require(keccak256(executor.lastSubmitData()) == keccak256(hex"050607"), "later submission data");
    }

    function testProposalCreatedRoundIsReadableInsideCallbacks() external {
        CreatedRoundObserver observer = new CreatedRoundObserver(address(submit));
        ProposalBody memory body =
            ProposalBody("Callback", "", address(observer), ExecutorMode.Callback, "");

        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        require(observer.createdRoundObserved() == 1, "create callback cannot read created round");
        require(observer.submittedRoundObserved() == 1, "submit callback cannot read created round");
        require(submit.proposalCreatedRound(TOKEN, proposalId) == 1, "wrong created round");
    }

    function testProposalCreatedRoundKeepsFirstCreationAcrossIdsRoundsAndResubmission() external {
        ProposalBody memory body =
            ProposalBody("Created round", "", address(0xE1E1), ExecutorMode.NoCallback, "");

        uint256 createdBlock = block.number;
        uint256 firstProposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);
        ProposalInfo[] memory infos =
            submit.proposalInfosByProposalIds(TOKEN, _asSingletonArray(firstProposalId));
        require(infos[0].head.createAtBlock == createdBlock, "creation block changed");

        vm.roll(200);
        stake.setGovPower(TOKEN, 2, 100);
        memberNFT.setOwner(2, address(this));
        uint256 secondProposalId = submit.submitNewProposal(TOKEN, 2, body, "", 2);

        require(submit.proposalCreatedRound(TOKEN, firstProposalId) == 1, "wrong first created round");
        require(submit.proposalCreatedRound(TOKEN, secondProposalId) == 2, "wrong second created round");

        vm.roll(300);
        submit.submit(TOKEN, 1, secondProposalId, "", 3);
        require(
            submit.proposalCreatedRound(TOKEN, secondProposalId) == 2,
            "resubmission overwrote created round"
        );
    }

    function testProposalCreatedRoundIsScopedByCommunity() external {
        ProposalBody memory body =
            ProposalBody("Created round", "", address(0xE1E1), ExecutorMode.NoCallback, "");

        uint256 firstProposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);
        vm.roll(200);
        stake.setGovPower(TOKEN2, 1, 100);
        stake.setTotalGovPower(TOKEN2, 1000);
        uint256 secondProposalId = submit.submitNewProposal(TOKEN2, 1, body, "", 2);

        require(firstProposalId == secondProposalId, "fixture should reuse proposal id");
        require(submit.proposalCreatedRound(TOKEN, firstProposalId) == 1, "wrong first token round");
        require(submit.proposalCreatedRound(TOKEN2, secondProposalId) == 2, "wrong second token round");
    }

    function testProposalCreatedRoundDoesNotReadPhase() external {
        ProposalBody memory body =
            ProposalBody("Created round", "", address(0xE1E1), ExecutorMode.NoCallback, "");
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        vm.etch(address(phase), hex"00");

        require(submit.proposalCreatedRound(TOKEN, proposalId) == 1, "created round read phase");
    }

    function testProposalCreatedRoundRejectsUnassignedIdsLikeProposalExecutor() external {
        ProposalBody memory body =
            ProposalBody("Created round", "", address(0xE1E1), ExecutorMode.NoCallback, "");
        submit.submitNewProposal(TOKEN, 1, body, "", 1);

        uint256[3] memory missing;
        missing[0] = 0;
        missing[1] = 2;
        missing[2] = type(uint256).max;
        for (uint256 i = 0; i < missing.length; i++) {
            bytes memory expected = abi.encodeWithSelector(
                ISubmitErrors.ProposalNotFound.selector,
                TOKEN,
                missing[i]
            );
            (bool createdRoundOk, bytes memory createdRoundData) = address(submit).call(
                abi.encodeCall(submit.proposalCreatedRound, (TOKEN, missing[i]))
            );
            (bool executorOk, bytes memory executorData) = address(submit).call(
                abi.encodeCall(submit.proposalExecutor, (TOKEN, missing[i]))
            );
            require(!createdRoundOk && keccak256(createdRoundData) == keccak256(expected), "created round error");
            require(!executorOk && keccak256(executorData) == keccak256(expected), "executor error");
        }
    }

    function testProposalCreatedRoundReadIsCheaperThanComposedRead() external {
        ProposalBody memory body =
            ProposalBody("Created round", "", address(0xE1E1), ExecutorMode.NoCallback, "");

        vm.cool(address(submit));
        vm.cool(address(phase));
        vm.cool(address(stake));
        vm.cool(address(memberNFT));
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);
        uint256 createGasUsed = vm.lastFrameGas().gasTotalUsed;

        vm.cool(address(submit));
        uint256 directRound = submit.proposalCreatedRound(TOKEN, proposalId);
        uint256 directGasUsed = vm.lastFrameGas().gasTotalUsed;

        vm.cool(address(submit));
        vm.cool(address(phase));
        ProposalInfo[] memory infos =
            submit.proposalInfosByProposalIds(TOKEN, _asSingletonArray(proposalId));
        uint256 infoGasUsed = vm.lastFrameGas().gasTotalUsed;
        uint256 composedRound = phase.phaseAtBlock(infos[0].head.createAtBlock);
        uint256 phaseGasUsed = vm.lastFrameGas().gasTotalUsed;
        uint256 composedGasUsed = infoGasUsed + phaseGasUsed;

        require(directRound == composedRound, "direct and composed rounds differ");
        require(directGasUsed < composedGasUsed, "direct read should be cheaper");
        emit ReadGasMeasured({
            metric: "submitNewProposal",
            gasUsed: createGasUsed
        });
        emit ReadGasMeasured({
            metric: "proposalCreatedRound",
            gasUsed: directGasUsed
        });
        emit ReadGasMeasured({
            metric: "proposalInfosByProposalIds",
            gasUsed: infoGasUsed
        });
        emit ReadGasMeasured({
            metric: "phaseAtBlock",
            gasUsed: phaseGasUsed
        });
    }

    function testSubmissionCallbackFailureRollsBackNewProposalAndRoundSlot() external {
        MockExecutor executor = new MockExecutor();
        executor.setRejectSubmission(true);
        ProposalBody memory body = ProposalBody("Callback", "", address(executor), ExecutorMode.Callback, hex"01");

        vm.expectRevert(abi.encodeWithSelector(MockExecutor.SubmissionRejected.selector));
        submit.submitNewProposal(TOKEN, 1, body, hex"02", 1);
        (, uint256 totalCount) = submit.proposalIds(TOKEN, 0, 0, false);
        require(totalCount == 0 && executor.lastCreatedProposalId() == 0, "creation rolled back");
        require(submit.proposalIdBySubmitterId(TOKEN, 1, 1) == 0, "submission rolled back");

        executor.setRejectSubmission(false);
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);
        require(proposalId == 1 && executor.lastSubmittedRound() == 1, "first submission retried");
        require(executor.lastSubmitData().length == 0, "empty submission still called");

        vm.roll(200);
        executor.setRejectSubmission(true);
        vm.expectRevert(abi.encodeWithSelector(MockExecutor.SubmissionRejected.selector));
        submit.submit(TOKEN, 1, proposalId, hex"03", 2);
        require(!submit.isSubmitted(TOKEN, 2, proposalId), "later submission rolled back");
        require(submit.isSubmitted(TOKEN, 1, proposalId), "original submission preserved");
    }

    function testGasBurningExecutorRevertsTheWholeCallAndLeavesNoState() external {
        GasBurningExecutor executor = new GasBurningExecutor();
        stake.setGovPower(TOKEN, 2, 100);
        stake.setGovPower(TOKEN, 3, 100);

        // Control: the same executor address without a callback must succeed under the same budget.
        ProposalBody memory controlBody = ProposalBody({
            title: "Control",
            details: "No callback, so the executor is never entered",
            executor: address(executor),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        vm.prank(ALICE);
        uint256 controlId = submit.submitNewProposal(TOKEN, 2, controlBody, "", 1);
        require(controlId == 1, "control call must succeed");

        ProposalBody memory bombBody = ProposalBody({
            title: "Bomb",
            details: "The create callback burns everything it is given",
            executor: address(executor),
            executorMode: ExecutorMode.Callback,
            creationData: ""
        });
        vm.prank(BOB);
        (bool ok,) = address(submit).call{gas: 1_000_000}(
            abi.encodeCall(submit.submitNewProposal, (TOKEN, 3, bombBody, "", 1))
        );
        require(!ok, "the gas-burning callback must fail the outer call");

        (, uint256 count) = submit.proposalIds(TOKEN, 0, 0, false);
        require(count == 1, "the reverted call leaves no proposal behind");
        require(submit.proposalIdBySubmitterId(TOKEN, 1, 3) == 0, "no submitter record survives");
        require(!submit.isSubmitted(TOKEN, 1, controlId + 1), "no submit record survives");
    }

    function testExecutorCannotReenterSubmitForTheSameMemberInTheRound() external {
        // Round 1: member 2 (ALICE) creates the proposal the re-entry will use.
        stake.setGovPower(TOKEN, 2, 100);
        ProposalBody memory seedBody = ProposalBody({
            title: "Seed",
            details: "Created in round 1 by another member",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        vm.prank(ALICE);
        uint256 seedProposalId = submit.submitNewProposal(TOKEN, 2, seedBody, "", 1);

        // Round 2: member 1 belongs to the re-entering executor, so the re-entry clears the owner gate.
        vm.roll(200);
        require(phase.currentPhase() == 2, "fixture moved to round 2");
        ReenteringSubmitter reentering = new ReenteringSubmitter(address(submit), TOKEN, 1, seedProposalId);
        memberNFT.setOwner(1, address(reentering));
        reentering.arm();

        ProposalBody memory body = ProposalBody({
            title: "Re-entry",
            details: "Its create callback re-enters submit for the seed proposal",
            executor: address(reentering),
            executorMode: ExecutorMode.Callback,
            creationData: ""
        });
        uint256 proposalId = reentering.submitNewProposal(body);

        require(proposalId == seedProposalId + 1, "the outer proposal is created");
        require(reentering.reentered(), "the callback re-entered submit");
        bytes memory reason = reentering.reentryRevertData();
        bytes4 selector;
        assembly {
            selector := mload(add(reason, 32))
        }
        require(selector == ISubmitErrors.MemberAlreadySubmitted.selector, "re-entry hits the round quota");
        require(!submit.isSubmitted(TOKEN, 2, seedProposalId), "the re-entered proposal stays unsubmitted");
        require(submit.isSubmitted(TOKEN, 2, proposalId), "the outer submission stands");
    }

    function testSubmitNewProposalRejectsEmptyTitle() external {
        ProposalBody memory body = ProposalBody({
            title: "",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        bytes memory expected = abi.encodeWithSelector(ISubmitErrors.TitleEmpty.selector);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submitNewProposal, (TOKEN, 1, body, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "should reject empty title");
    }

    function testSubmitNewProposalRejectsZeroExecutor() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        bytes memory expected = abi.encodeWithSelector(ISubmitErrors.ZeroExecutorAddress.selector);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submitNewProposal, (TOKEN, 1, body, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "should reject zero executor");
    }

    function testSubmitNewProposalRejectsCallbackToEOA() external {
        ProposalBody memory body = ProposalBody({
            title: "Bad Callback",
            details: "EOA executor",
            executor: address(0x1),
            executorMode: ExecutorMode.Callback,
            creationData: ""
        });
        bytes memory expected = abi.encodeWithSelector(ISubmitErrors.CallbackExecutorNotContract.selector, address(0x1));
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submitNewProposal, (TOKEN, 1, body, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "should reject callback to EOA");
    }

    function testSubmitNewProposalRejectsNonOwner() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        bytes memory expected = abi.encodeWithSelector(ISubmitErrors.NotMemberOwner.selector, 2);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submitNewProposal, (TOKEN, 2, body, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "should reject non-owner");
    }

    function testSubmitNewProposalRejectsInsufficientGovPower() external {
        stake.setGovPower(TOKEN, 1, 9);
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        bytes memory expected =
            abi.encodeWithSelector(ISubmitErrors.InsufficientGovPower.selector, TOKEN, 1, 10, 9);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submitNewProposal, (TOKEN, 1, body, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "should reject insufficient governance power");
    }

    function testSubmitNewProposalChecksAuthBeforeParameters() external {
        ProposalBody memory body = ProposalBody({
            title: "",
            details: "",
            executor: address(0),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        bytes memory expected = abi.encodeWithSelector(ISubmitErrors.NotMemberOwner.selector, 2);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submitNewProposal, (TOKEN, 2, body, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "auth before parameters");
    }

    function testSubmitNewProposalChecksParametersBeforeThreshold() external {
        stake.setGovPower(TOKEN, 1, 9);
        ProposalBody memory body = ProposalBody({
            title: "",
            details: "",
            executor: address(0),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        bytes memory expected = abi.encodeWithSelector(ISubmitErrors.TitleEmpty.selector);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submitNewProposal, (TOKEN, 1, body, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "parameters before threshold");
    }

    function testSubmitChecksAuthBeforeProposalExistence() external {
        bytes memory expected = abi.encodeWithSelector(ISubmitErrors.NotMemberOwner.selector, 2);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submit, (TOKEN, 2, 999, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "auth before existence");
    }

    function testSubmitChecksProposalExistenceBeforeThreshold() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        submit.submitNewProposal(TOKEN, 1, body, "", 1);

        vm.roll(200);
        stake.setGovPower(TOKEN, 1, 9);
        bytes memory expected = abi.encodeWithSelector(ISubmitErrors.ProposalNotFound.selector, TOKEN, uint256(999));
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submit, (TOKEN, 1, 999, "", 2))
        );
        require(!ok && keccak256(data) == keccak256(expected), "existence before threshold");
    }

    // ============ Proposal Submission Tests ============

    function testOneBasedProposalIdsAcrossCreateReadAndResubmit() external {
        MockExecutor executor = new MockExecutor();
        ProposalBody memory body = ProposalBody("first", "", address(executor), ExecutorMode.Callback, "");
        require(submit.submitNewProposal(TOKEN, 1, body, "", 1) == 1, "first id");
        require(executor.lastCreatedProposalId() == 1 && executor.lastSubmittedProposalId() == 1, "first callbacks");
        require(submit.proposalIdBySubmitterId(TOKEN, 1, 1) == 1, "submitted member");
        require(submit.proposalIdBySubmitterId(TOKEN, 1, 2) == 0, "absent member");
        require(!submit.isSubmitted(TOKEN, 1, 0) && submit.submitterIdByProposalId(TOKEN, 1, 0) == 0, "zero sentinel");

        vm.roll(200);
        stake.setGovPower(TOKEN, 2, 100);
        memberNFT.setOwner(2, address(this));
        body.title = "second";
        require(submit.submitNewProposal(TOKEN, 2, body, "", 2) == 2, "next id");
        require(executor.lastCreatedProposalId() == 2 && executor.lastSubmittedProposalId() == 2, "last callbacks");

        vm.roll(300);
        submit.submit(TOKEN, 1, 1, "", 3);
        require(executor.lastCreatedProposalId() == 2 && executor.lastSubmittedProposalId() == 1, "resubmit callback");
        require(submit.proposalIdBySubmitterId(TOKEN, 3, 1) == 1, "resubmit lookup");
        require(submit.submitterIdByProposalId(TOKEN, 3, 1) == 1, "reverse lookup");

        (uint256[] memory ids, uint256 count) = submit.proposalIds(TOKEN, 0, 10, false);
        require(count == 2 && ids.length == 2 && ids[0] == 1 && ids[1] == 2, "ids and count");
        (ids, count) = submit.proposalIdsByAuthor(TOKEN, 1, 0, 10, true);
        require(count == 1 && ids.length == 1 && ids[0] == 1, "author ids");
        (ids, count) = submit.proposalIdsByAuthor(TOKEN, 2, 0, 10, false);
        require(count == 1 && ids.length == 1 && ids[0] == 2, "author 2 ids");
        ProposalInfo[] memory infos = submit.proposalInfosByProposalIds(TOKEN, ids);
        require(infos[0].head.id == 2 && keccak256(bytes(infos[0].body.title)) == keccak256("second"), "last detail");
        (SubmitInfo[] memory records, uint256 total) = submit.submitInfos(TOKEN, 3, 0, 10, false);
        require(total == 1 && records[0].proposalId == 1, "submission ids");

        ids = new uint256[](1);
        for (uint256 i = 0; i < 3; i++) {
            ids[0] = i == 0 ? 0 : (i == 1 ? 3 : type(uint256).max);
            bytes32 expected = keccak256(abi.encodeWithSelector(ISubmitErrors.ProposalNotFound.selector, TOKEN, ids[0]));
            (bool ok, bytes memory data) = address(submit).call(abi.encodeCall(submit.proposalInfosByProposalIds, (TOKEN, ids)));
            require(!ok && keccak256(data) == expected, "missing detail");
            (ok, data) = address(submit).call(abi.encodeCall(submit.submit, (TOKEN, 1, ids[0], "", 3)));
            require(!ok && keccak256(data) == expected, "missing submission");
        }
    }

    function testProposalExecutorMatchesTheRecordAndRejectsUnassignedIds() external {
        MockExecutor executor = new MockExecutor();
        ProposalBody memory body = ProposalBody("first", "", address(executor), ExecutorMode.Callback, "");
        require(submit.submitNewProposal(TOKEN, 1, body, "", 1) == 1, "first id");

        (address stored, ExecutorMode mode) = submit.proposalExecutor(TOKEN, 1);
        require(stored == address(executor) && mode == ExecutorMode.Callback, "callback executor");

        vm.roll(200);
        stake.setGovPower(TOKEN, 2, 100);
        memberNFT.setOwner(2, address(this));
        ProposalBody memory noCallback =
            ProposalBody("second", "", address(0xE1E1), ExecutorMode.NoCallback, "");
        require(submit.submitNewProposal(TOKEN, 2, noCallback, "", 2) == 2, "next id");
        (stored, mode) = submit.proposalExecutor(TOKEN, 2);
        require(stored == address(0xE1E1) && mode == ExecutorMode.NoCallback, "no callback executor");

        uint256[] memory ids = new uint256[](2);
        ids[0] = 2;
        ids[1] = 1;
        ProposalInfo[] memory infos = submit.proposalInfosByProposalIds(TOKEN, ids);
        for (uint256 i = 0; i < ids.length; i++) {
            (address fromRecord, ExecutorMode modeFromRecord) = submit.proposalExecutor(TOKEN, ids[i]);
            require(fromRecord == infos[i].body.executor, "executor agrees with the record");
            require(modeFromRecord == infos[i].body.executorMode, "mode agrees with the record");
        }

        uint256[3] memory missing;
        missing[0] = 0;
        missing[1] = 3;
        missing[2] = type(uint256).max;
        for (uint256 i = 0; i < missing.length; i++) {
            bytes32 expected = keccak256(abi.encodeWithSelector(ISubmitErrors.ProposalNotFound.selector, TOKEN, missing[i]));
            (bool ok, bytes memory data) = address(submit).call(abi.encodeCall(submit.proposalExecutor, (TOKEN, missing[i])));
            require(!ok && keccak256(data) == expected, "missing executor");
        }
    }

    /// §3.4.4：本轮首笔推举先发 `ProposalSubmitted`，之后 `Phase.sync()` 才发 `PhaseSynchronized`。
    function testFirstSubmitPrecedesPhaseSync() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });

        vm.recordLogs();
        submit.submitNewProposal(TOKEN, 1, body, "", 1);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        bytes32 submittedTopic = keccak256("ProposalSubmitted(address,uint256,uint256,uint256)");
        bytes32 syncedTopic = keccak256("PhaseSynchronized(uint256,uint256,uint256)");
        uint256 submittedIndex = type(uint256).max;
        uint256 syncedIndex = type(uint256).max;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics.length == 0) continue;
            if (logs[i].emitter == address(submit) && logs[i].topics[0] == submittedTopic) submittedIndex = i;
            if (logs[i].emitter == address(phase) && logs[i].topics[0] == syncedTopic) syncedIndex = i;
        }
        require(submittedIndex != type(uint256).max, "missing ProposalSubmitted");
        require(syncedIndex != type(uint256).max, "missing PhaseSynchronized");
        require(submittedIndex < syncedIndex, "the submit fact must precede the phase sync");
    }

    function testSubmitExistingProposal() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        vm.roll(200);
        stake.setGovPower(TOKEN, 3, 100);
        memberNFT.setOwner(3, address(this));
        vm.recordLogs();
        submit.submit(TOKEN, 3, proposalId, "", 2);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 topic = keccak256("ProposalSubmitted(address,uint256,uint256,uint256)");
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(submit) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != topic) continue;
            require(logs[i].topics.length == 4, "three indexed arguments");
            require(logs[i].topics[1] == bytes32(uint256(uint160(TOKEN))), "event token");
            require(logs[i].topics[2] == bytes32(uint256(3)), "event submitter");
            require(logs[i].topics[3] == bytes32(proposalId), "event proposal");
            require(abi.decode(logs[i].data, (uint256)) == 2, "event round");
            found = true;
        }
        require(found, "missing ProposalSubmitted");
        require(submit.isSubmitted(TOKEN, 2, proposalId), "not submitted in round 2");
        require(submit.proposalIdBySubmitterId(TOKEN, 2, 3) == proposalId, "wrong lookup");
        require(submit.submitterIdByProposalId(TOKEN, 2, proposalId) == 3, "wrong submitter lookup");
    }

    function testSubmitRejectsNonExistentProposal() external {
        bytes memory expected = abi.encodeWithSelector(ISubmitErrors.ProposalNotFound.selector, TOKEN, 999);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submit, (TOKEN, 1, 999, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "should reject non-existent proposal");
    }

    function testSubmitRejectsAlreadySubmittedProposal() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        stake.setGovPower(TOKEN, 2, 100);
        memberNFT.setOwner(2, address(this));
        bytes memory expected =
            abi.encodeWithSelector(ISubmitErrors.ProposalAlreadySubmitted.selector, TOKEN, 1, proposalId);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submit, (TOKEN, 2, proposalId, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "should reject already submitted");
    }

    function testSubmitRejectsMultipleSubmissionsPerRound() external {
        // Create proposal 1 with member 1 (creates and submits in round 1)
        ProposalBody memory body = ProposalBody({
            title: "First",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        submit.submitNewProposal(TOKEN, 1, body, "", 1);

        // Create proposal 2 with member 2 (creates but doesn't submit yet)
        body.title = "Second";
        stake.setGovPower(TOKEN, 2, 100);
        memberNFT.setOwner(2, address(this));

        // We can't use submitNewProposal here because it auto-submits
        // Instead, we need to move to next round, create the proposal there,
        // then come back to round 1 to test the duplicate submission
        vm.roll(200); // Move to round 2
        uint256 proposalId2 = submit.submitNewProposal(TOKEN, 2, body, "", 2);

        // Roll back to round 1
        vm.roll(100);

        // Member 1 already submitted proposal 1 in round 1, try to submit proposal 2 in the same round
        bytes memory expected =
            abi.encodeWithSelector(ISubmitErrors.MemberAlreadySubmitted.selector, TOKEN, 1, 1);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submit, (TOKEN, 1, proposalId2, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "should reject second submission in same round");
    }

    function testSubmitRejectsNonOwner() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        vm.roll(200);
        bytes memory expected = abi.encodeWithSelector(ISubmitErrors.NotMemberOwner.selector, 2);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submit, (TOKEN, 2, proposalId, "", 2))
        );
        require(!ok && keccak256(data) == keccak256(expected), "should reject non-owner");
    }

    function testSubmitRejectsInsufficientGovPower() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        vm.roll(200);
        stake.setGovPower(TOKEN, 1, 9);
        bytes memory expected =
            abi.encodeWithSelector(ISubmitErrors.InsufficientGovPower.selector, TOKEN, 1, 10, 9);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submit, (TOKEN, 1, proposalId, "", 2))
        );
        require(!ok && keccak256(data) == keccak256(expected), "should reject insufficient governance power");
    }

    function testSubmitRejectsWhenCommunityHasZeroTotalGovPower() external {
        stake.setTotalGovPower(TOKEN, 0);
        ProposalBody memory body = ProposalBody("Test", "Details", address(0x1), ExecutorMode.NoCallback, "");

        bytes memory expected = abi.encodeWithSelector(ISubmitErrors.ZeroTotalGovPower.selector, TOKEN);
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submitNewProposal, (TOKEN, 1, body, "", 1))
        );
        require(!ok && keccak256(data) == keccak256(expected), "zero community votes");
        require(!submit.canSubmit(TOKEN, 1), "still cannot submit");
    }

    // ============ Query Function Tests ============

    function testProposalIdsWithPagination() external {
        ProposalBody memory body = ProposalBody({
            title: "Proposal",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });

        uint256 currentBlock = block.number;
        for (uint256 i = 0; i < 5; i++) {
            submit.submitNewProposal(TOKEN, 1, body, "", i + 1);
            currentBlock += 100;
            vm.roll(currentBlock);
        }

        (uint256[] memory ids, uint256 count) = submit.proposalIds(TOKEN, 0, 3, false);
        require(count == 5 && ids.length == 3, "wrong page 1 size");
        require(ids[0] == 1 && ids[1] == 2 && ids[2] == 3, "wrong page 1 ids");

        (ids, count) = submit.proposalIds(TOKEN, 3, 3, false);
        require(count == 5 && ids.length == 2, "wrong page 2 size");
        require(ids[0] == 4 && ids[1] == 5, "wrong page 2 ids");

        (ids, count) = submit.proposalIds(TOKEN, 0, 10, true);
        require(ids.length == 5 && ids[0] == 5 && ids[4] == 1, "wrong reverse order");
    }

    function testProposalIdsEmptyResults() external view {
        (uint256[] memory ids, uint256 count) = submit.proposalIds(TOKEN, 0, 10, false);
        require(count == 0 && ids.length == 0, "should be empty");

        (ids, count) = submit.proposalIds(TOKEN, 100, 10, false);
        require(count == 0 && ids.length == 0, "offset beyond range");

        (ids, count) = submit.proposalIds(TOKEN, 0, 0, false);
        require(count == 0 && ids.length == 0, "zero limit");
    }

    function testProposalIdsByAuthor() external {
        ProposalBody memory body = ProposalBody({
            title: "Proposal",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });

        submit.submitNewProposal(TOKEN, 1, body, "", 1);
        vm.roll(200);
        submit.submitNewProposal(TOKEN, 1, body, "", 2);

        stake.setGovPower(TOKEN, 2, 100);
        memberNFT.setOwner(2, address(this));
        vm.roll(300);
        submit.submitNewProposal(TOKEN, 2, body, "", 3);

        (uint256[] memory ids, uint256 count) = submit.proposalIdsByAuthor(TOKEN, 1, 0, 10, false);
        require(count == 2 && ids.length == 2 && ids[0] == 1 && ids[1] == 2, "author 1 proposals");

        (ids, count) = submit.proposalIdsByAuthor(TOKEN, 2, 0, 10, false);
        require(count == 1 && ids.length == 1 && ids[0] == 3, "author 2 proposals");

        (ids, count) = submit.proposalIdsByAuthor(TOKEN, 999, 0, 10, false);
        require(count == 0 && ids.length == 0, "non-existent author");
    }

    function testSubmitInfosQuery() external {
        ProposalBody memory body = ProposalBody({
            title: "Proposal",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });

        uint256 p1 = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        stake.setGovPower(TOKEN, 2, 100);
        memberNFT.setOwner(2, address(this));
        uint256 p2 = submit.submitNewProposal(TOKEN, 2, body, "", 1);

        (SubmitInfo[] memory infos, uint256 count) = submit.submitInfos(TOKEN, 1, 0, 10, false);
        require(count == 2 && infos.length == 2, "wrong count");
        require(infos[0].submitterId == 1 && infos[0].proposalId == p1, "wrong first submit");
        require(infos[1].submitterId == 2 && infos[1].proposalId == p2, "wrong second submit");

        (infos, count) = submit.submitInfos(TOKEN, 1, 0, 10, true);
        require(infos[0].submitterId == 2 && infos[1].submitterId == 1, "wrong reverse order");
    }

    function testProposalAndSubmitPaginationByExecutor() external {
        MockExecutor executorA = new MockExecutor();
        address executorB = address(0xBEEF01);
        stake.setGovPower(TOKEN, 2, 100);
        stake.setGovPower(TOKEN, 3, 100);
        ProposalBody memory bodyA = ProposalBody({
            title: "Executor A callback",
            details: "",
            executor: address(executorA),
            executorMode: ExecutorMode.Callback,
            creationData: ""
        });
        ProposalBody memory bodyB = ProposalBody({
            title: "Executor B",
            details: "",
            executor: executorB,
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });

        uint256 proposalA1 = submit.submitNewProposal(TOKEN, 1, bodyA, "", 1);
        vm.prank(ALICE);
        uint256 proposalB = submit.submitNewProposal(TOKEN, 2, bodyB, "", 1);

        bodyA.title = "Executor A without callback";
        bodyA.executorMode = ExecutorMode.NoCallback;
        vm.prank(BOB);
        uint256 proposalA2 = submit.submitNewProposal(TOKEN, 3, bodyA, "", 1);

        vm.roll(200);
        bodyA.title = "Executor A later";
        uint256 proposalA3 = submit.submitNewProposal(TOKEN, 1, bodyA, "", 2);
        vm.prank(ALICE);
        submit.submit(TOKEN, 2, proposalA2, "", 2);
        vm.prank(BOB);
        submit.submit(TOKEN, 3, proposalB, "", 2);

        (uint256[] memory ids, uint256 totalCount) =
            submit.proposalIdsByExecutor(TOKEN, address(executorA), 0, 2, false);
        require(totalCount == 3 && ids.length == 2, "executor proposal count and page size");
        require(ids[0] == proposalA1 && ids[1] == proposalA2, "executor proposal page");

        (ids, totalCount) = submit.proposalIdsByExecutor(TOKEN, address(executorA), 2, 2, false);
        require(totalCount == 3 && ids.length == 1 && ids[0] == proposalA3, "executor proposal last page");

        (ids, totalCount) = submit.proposalIdsByExecutor(TOKEN, address(executorA), 0, 3, true);
        require(totalCount == 3 && ids[0] == proposalA3 && ids[2] == proposalA1, "executor proposal reverse order");

        (ids, totalCount) = submit.proposalIdsByAuthorByExecutor(TOKEN, 1, address(executorA), 0, 10, false);
        require(totalCount == 2 && ids[0] == proposalA1 && ids[1] == proposalA3, "author and executor index");

        (ids, totalCount) = submit.proposalIdsByAuthorByExecutor(TOKEN, 1, executorB, 0, 10, false);
        require(totalCount == 0 && ids.length == 0, "author with another executor");

        (SubmitInfo[] memory infos, uint256 submitCount) =
            submit.submitInfosByExecutor(TOKEN, 2, address(executorA), 0, 1, false);
        require(submitCount == 2 && infos.length == 1, "executor submissions and page size");
        require(infos[0].submitterId == 1 && infos[0].proposalId == proposalA3, "first executor submission");

        (infos, submitCount) = submit.submitInfosByExecutor(TOKEN, 2, address(executorA), 1, 2, false);
        require(submitCount == 2 && infos.length == 1, "executor submission last page");
        require(infos[0].submitterId == 2 && infos[0].proposalId == proposalA2, "second executor submission");

        (infos, submitCount) = submit.submitInfosByExecutor(TOKEN, 2, address(executorA), 0, 2, true);
        require(
            submitCount == 2 && infos[0].proposalId == proposalA2 && infos[1].proposalId == proposalA3,
            "executor submission reverse order"
        );

        (infos, submitCount) = submit.submitInfosByExecutor(TOKEN, 2, executorB, 0, 10, false);
        require(submitCount == 1 && infos.length == 1 && infos[0].proposalId == proposalB, "other executor submission");
    }

    function testLookupMappings() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        uint256 submitterId = 2;
        stake.setGovPower(TOKEN, submitterId, 100);
        vm.prank(ALICE);
        uint256 proposalId = submit.submitNewProposal(TOKEN, submitterId, body, "", 1);

        require(proposalId != submitterId, "test requires distinct IDs");
        require(submit.proposalIdBySubmitterId(TOKEN, 1, submitterId) == proposalId, "wrong proposalId by submitter");
        require(submit.submitterIdByProposalId(TOKEN, 1, proposalId) == submitterId, "wrong submitterId by proposal");
        require(submit.proposalIdBySubmitterId(TOKEN, 1, 999) == 0, "non-existent submitter");
        require(submit.submitterIdByProposalId(TOKEN, 1, 999) == 0, "non-existent proposal");

        vm.roll(200);
        require(submit.proposalIdBySubmitterId(TOKEN, 2, submitterId) == 0, "member has not submitted in round 2");
        require(submit.submitterIdByProposalId(TOKEN, 2, proposalId) == 0, "proposal has not been submitted in round 2");
    }

    // ============ Multi-Token Tests ============

    function testMultipleTokensIndependent() external {
        ProposalBody memory body = ProposalBody({
            title: "Token1 Proposal",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });

        stake.setTotalGovPower(TOKEN, 1000);
        stake.setGovPower(TOKEN, 1, 100);
        uint256 p1 = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        vm.roll(200);
        stake.setTotalGovPower(TOKEN2, 1000);
        stake.setGovPower(TOKEN2, 1, 100);
        body.title = "Token2 Proposal";
        uint256 p2 = submit.submitNewProposal(TOKEN2, 1, body, "", 2);

        require(p1 == 1 && p2 == 1, "both should be id 1");
        require(submit.isSubmitted(TOKEN, 1, p1), "token1 submitted");
        require(submit.isSubmitted(TOKEN2, 2, p2), "token2 submitted");
        require(!submit.isSubmitted(TOKEN, 2, p2), "token1 not submitted for p2");

        (uint256[] memory ids1,) = submit.proposalIds(TOKEN, 0, 10, false);
        (uint256[] memory ids2,) = submit.proposalIds(TOKEN2, 0, 10, false);
        require(ids1.length == 1 && ids2.length == 1, "independent proposal lists");
    }

    // ============ Phase Integration Tests ============

    function testSubmitUsesSharedPhaseAfterCalibration() external {
        ProposalBody memory body = ProposalBody("first", "", address(0x1), ExecutorMode.NoCallback, "");
        uint256 id = submit.submitNewProposal(TOKEN, 1, body, "", 1);
        vm.roll(201);
        vm.warp(1505);
        require(submit.currentRound() == 2, "round before sync");

        stake.setGovPower(TOKEN, 2, 100);
        memberNFT.setOwner(2, address(this));
        submit.submit(TOKEN, 2, id, "", 2);
        require(submit.currentRound() == 2 && phase.currentPhase() == 2, "current round unchanged");
        (uint256 start, uint256 length) = phase.phaseInfo(3);
        require(start == 300 && length == 200, "future phase calibrated");

        vm.roll(400);
        vm.warp(2500);
        require(phase.currentPhase() == 3 && submit.currentRound() == 3, "shared calibrated round");
        submit.submit(TOKEN, 1, id, "", 3);
        require(submit.isSubmitted(TOKEN, 3, id), "submission in calibrated round");
        require(!submit.isSubmitted(TOKEN, 4, id), "no future submission");
    }

    function testCurrentRoundMatchesPhase() external view {
        require(submit.currentRound() == phase.currentPhase(), "round should match phase");
    }

    function testFirstSubmitTriggersPhaseSync() external {
        ProposalBody memory body = ProposalBody({
            title: "First",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });

        vm.roll(201);
        vm.warp(1505);
        uint256 phaseBefore = phase.currentPhase();
        submit.submitNewProposal(TOKEN, 1, body, "", 2);
        uint256 phaseAfter = phase.currentPhase();
        require(phaseAfter >= phaseBefore, "phase should sync");
    }

    // ============ Edge Case Tests ============

    function testProposalIdIncrementsCorrectly() external {
        ProposalBody memory body = ProposalBody({
            title: "Proposal",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });

        uint256 currentBlock = block.number;
        for (uint256 i = 1; i <= 10; i++) {
            uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", i);
            require(proposalId == i, "wrong proposal id");
            currentBlock += 100;
            vm.roll(currentBlock);
        }
    }

    function testCanResubmitAcrossMultipleRounds() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        uint256 currentBlock = block.number;
        for (uint256 round = 2; round <= 5; round++) {
            currentBlock += 100;
            vm.roll(currentBlock);
            submit.submit(TOKEN, 1, proposalId, "", round);
            require(submit.isSubmitted(TOKEN, round, proposalId), "not submitted in round");
            require(submit.proposalIdBySubmitterId(TOKEN, round, 1) == proposalId, "wrong lookup");
        }
    }

    function testDifferentMembersCanSubmitSameProposal() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        vm.roll(200);
        stake.setGovPower(TOKEN, 2, 100);
        memberNFT.setOwner(2, address(this));
        submit.submit(TOKEN, 2, proposalId, "", 2);

        require(submit.proposalIdBySubmitterId(TOKEN, 1, 1) == proposalId, "member 1 submission");
        require(submit.proposalIdBySubmitterId(TOKEN, 2, 2) == proposalId, "member 2 submission");
    }

    function testProposalWithLargeData() external {
        bytes memory largeData = new bytes(960);
        largeData[959] = 0x01;
        ProposalBody memory body = ProposalBody({
            title: "Large Data Proposal",
            details: "With large executor data",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: largeData
        });
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);
        require(proposalId == 1, "should create proposal with large data");

        ProposalInfo[] memory infos = submit.proposalInfosByProposalIds(TOKEN, _asSingletonArray(proposalId));
        require(keccak256(infos[0].body.creationData) == keccak256(largeData), "data not preserved");
    }

    function testProposalWithLongStrings() external {
        string memory longTitle = "This is a very long title that contains a lot of text to test the string handling capabilities";
        string memory longDetails = "This is an extremely long details section that would typically contain a comprehensive description of the proposal including all the necessary information that voters would need to make an informed decision about whether to support or reject this particular proposal";

        ProposalBody memory body = ProposalBody({
            title: longTitle,
            details: longDetails,
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        ProposalInfo[] memory infos = submit.proposalInfosByProposalIds(TOKEN, _asSingletonArray(proposalId));
        require(
            keccak256(bytes(infos[0].body.title)) == keccak256(bytes(longTitle)),
            "title not preserved"
        );
        require(
            keccak256(bytes(infos[0].body.details)) == keccak256(bytes(longDetails)),
            "details not preserved"
        );
    }

    function testBlockNumberRecordedCorrectly() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });

        uint256 currentBlock = block.number;
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        ProposalInfo[] memory infos = submit.proposalInfosByProposalIds(TOKEN, _asSingletonArray(proposalId));
        require(infos[0].head.createAtBlock == currentBlock, "wrong block number");
    }

    function testAuthorRecordedCorrectly() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });

        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        ProposalInfo[] memory infos = submit.proposalInfosByProposalIds(TOKEN, _asSingletonArray(proposalId));
        require(infos[0].head.author == 1, "wrong author");
    }

    // ============ Boundary Value Tests ============

    function testSubmissionLimitPerTokenAndRound() external {
        ProposalBody memory body = ProposalBody("Proposal", "", address(0x1), ExecutorMode.NoCallback, "");
        uint256 oldProposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);
        vm.roll(200);

        // These submissions represent separate transactions in the same round.
        vm.pauseGasMetering();
        for (uint256 memberId = 1; memberId <= 200; memberId++) {
            memberNFT.setOwner(memberId, address(this));
            stake.setGovPower(TOKEN, memberId, 100);
            submit.submitNewProposal(TOKEN, memberId, body, "", 2);
        }
        vm.resumeGasMetering();

        memberNFT.setOwner(201, address(this));
        stake.setGovPower(TOKEN, 201, 100);
        require(submit.canSubmit(TOKEN, 201), "vote threshold still met");
        vm.expectRevert(abi.encodeWithSelector(ISubmitErrors.SubmitRoundFull.selector, TOKEN, 2, 200));
        submit.submitNewProposal(TOKEN, 201, body, "", 2);
        vm.expectRevert(abi.encodeWithSelector(ISubmitErrors.SubmitRoundFull.selector, TOKEN, 2, 200));
        submit.submit(TOKEN, 201, oldProposalId, "", 2);

        (, uint256 count) = submit.submitInfos(TOKEN, 2, 0, 0, false);
        require(count == 200, "round limit");
        (, count) = submit.proposalIds(TOKEN, 0, 0, false);
        require(count == 201, "failed creation rolled back");
        (, count) = submit.proposalIdsByAuthor(TOKEN, 201, 0, 0, false);
        require(count == 0, "failed author index rolled back");
        require(submit.proposalIdBySubmitterId(TOKEN, 2, 201) == 0, "failed submission consumed no member slot");
        require(!submit.isSubmitted(TOKEN, 2, oldProposalId), "old proposal not submitted");

        stake.setTotalGovPower(TOKEN2, 1000);
        stake.setGovPower(TOKEN2, 201, 100);
        require(submit.submitNewProposal(TOKEN2, 201, body, "", 2) == 1, "other token independent");

        vm.roll(300);
        submit.submit(TOKEN, 201, oldProposalId, "", 3);
        require(submit.isSubmitted(TOKEN, 3, oldProposalId), "old proposal accepted next round");
        require(submit.submitNewProposal(TOKEN, 1, body, "", 3) == 202, "new proposal accepted beyond history of 200");
    }

    function testThresholdBoundaries() external {
        // Test exact threshold
        stake.setGovPower(TOKEN, 1, 10);
        stake.setTotalGovPower(TOKEN, 1000);
        require(submit.canSubmit(TOKEN, 1), "should submit at exact threshold");

        // Test just below threshold
        stake.setGovPower(TOKEN, 1, 9);
        require(!submit.canSubmit(TOKEN, 1), "should not submit below threshold");

        // Test just above threshold
        stake.setGovPower(TOKEN, 1, 11);
        require(submit.canSubmit(TOKEN, 1), "should submit above threshold");
    }

    function testMaximumThreshold() external {
        Submit newSubmit = new Submit(address(phase), address(stake), address(memberNFT), 1000);
        stake.setGovPower(TOKEN, 1, 1000);
        stake.setTotalGovPower(TOKEN, 1000);
        require(newSubmit.canSubmit(TOKEN, 1), "should submit at max threshold");
    }

    function testMinimumThreshold() external {
        Submit newSubmit = new Submit(address(phase), address(stake), address(memberNFT), 1);
        stake.setGovPower(TOKEN, 1, 1);
        stake.setTotalGovPower(TOKEN, 1000);
        require(newSubmit.canSubmit(TOKEN, 1), "should submit at min threshold");
    }

    function testLargeVoteNumbers() external {
        stake.setGovPower(TOKEN, 1, type(uint256).max / 1000);
        stake.setTotalGovPower(TOKEN, type(uint256).max / 1000);
        require(submit.canSubmit(TOKEN, 1), "should handle large numbers");
    }

    // ============ Gas Optimization Tests ============

    function testMultipleProposalsBatchQuery() external {
        ProposalBody memory body = ProposalBody({
            title: "Test",
            details: "Details",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });

        uint256[] memory ids = new uint256[](5);
        uint256 currentBlock = block.number;
        for (uint256 i = 0; i < 5; i++) {
            ids[i] = submit.submitNewProposal(TOKEN, 1, body, "", i + 1);
            currentBlock += 100;
            vm.roll(currentBlock);
        }

        ProposalInfo[] memory infos = submit.proposalInfosByProposalIds(TOKEN, ids);
        require(infos.length == 5, "wrong batch size");
        for (uint256 i = 0; i < 5; i++) {
            require(infos[i].head.id == ids[i], "wrong id in batch");
        }
    }

    // ============ Event and Bounds Tests ============

    function testProposalCreatedCarriesCreationData() external {
        MockExecutor executor = new MockExecutor();
        bytes memory creationData = hex"010203";
        ProposalBody memory body = ProposalBody({
            title: "Test Proposal",
            details: "Detailed description",
            executor: address(executor),
            executorMode: ExecutorMode.Callback,
            creationData: creationData
        });

        // A prior proposal keeps `proposalId` and `authorId` from collapsing onto the same value.
        stake.setGovPower(TOKEN, 2, 100);
        vm.prank(ALICE);
        submit.submitNewProposal(TOKEN, 2, body, "", 1);
        vm.recordLogs();
        uint256 proposalId = submit.submitNewProposal(TOKEN, 1, body, "", 1);

        bytes32 topic = keccak256("ProposalCreated(address,uint256,uint256,address,uint8,bytes,string,string)");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(submit) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != topic) continue;
            require(logs[i].topics.length == 4, "three indexed arguments");
            require(logs[i].topics[1] == bytes32(uint256(uint160(TOKEN))), "event token");
            require(logs[i].topics[2] == bytes32(proposalId), "event proposal id");
            require(logs[i].topics[3] == bytes32(uint256(1)), "event author");
            (
                address executorAddress,
                uint8 executorMode,
                bytes memory emittedCreationData,
                string memory title,
                string memory details
            ) = abi.decode(logs[i].data, (address, uint8, bytes, string, string));
            require(keccak256(bytes(title)) == keccak256("Test Proposal"), "event title");
            require(keccak256(bytes(details)) == keccak256("Detailed description"), "event details");
            require(executorAddress == address(executor), "event executor");
            require(executorMode == uint8(ExecutorMode.Callback), "event executor mode");
            require(keccak256(emittedCreationData) == keccak256(creationData), "event creation data");
            found = true;
        }
        require(found, "missing ProposalCreated");
    }

    function testProposalMetadataBounds() external {
        ProposalBody memory body = ProposalBody({
            title: _repeat("T", 257),
            details: "",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: ""
        });
        _expectSubmitRevert(
            body, abi.encodeWithSelector(ISubmitErrors.TitleTooLong.selector, 257, 256), "title bound"
        );

        body.title = _repeat("T", 256);
        require(submit.submitNewProposal(TOKEN, 1, body, "", 1) == 1, "256-byte title accepted");
        body.title = "ok";
        body.details = _repeat("D", 1025);
        _expectSubmitRevert(
            body, abi.encodeWithSelector(ISubmitErrors.DetailsTooLong.selector, 1025, 1024), "details bound"
        );

        body.details = "";
        body.creationData = new bytes(16 * 1024 + 1);
        _expectSubmitRevert(
            body,
            abi.encodeWithSelector(ISubmitErrors.CreationDataTooLarge.selector, 16 * 1024 + 1, 16 * 1024),
            "creation data bytes"
        );
    }

    function testProposalCreationDataRejectsOversizedVerificationSchema() external {
        string[] memory keys = new string[](16);
        string[] memory descriptions = new string[](16);
        for (uint256 i; i < 16; ++i) {
            keys[i] = _repeat("K", 1024);
            descriptions[i] = "d";
        }

        bytes memory data = abi.encode(keys, descriptions);
        require(data.length > 16 * 1024, "schema payload must exceed the cap");

        ProposalBody memory body = ProposalBody({
            title: "t",
            details: "",
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: data
        });
        _expectSubmitRevert(
            body,
            abi.encodeWithSelector(ISubmitErrors.CreationDataTooLarge.selector, data.length, 16 * 1024),
            "schema payload cap"
        );
    }

    function testProposalMetadataAcceptsExactBounds() external {
        ProposalBody memory body = ProposalBody({
            title: _repeat("T", 256),
            details: _repeat("D", 1024),
            executor: address(0x1),
            executorMode: ExecutorMode.NoCallback,
            creationData: new bytes(16 * 1024)
        });

        (bool ok, bytes memory result) =
            address(submit).call(abi.encodeCall(submit.submitNewProposal, (TOKEN, 1, body, "", 1)));
        require(ok, "exact bounds accepted");
        require(result.length == 32, "proposal id returned");
    }

    function _expectSubmitRevert(ProposalBody memory body, bytes memory expected, string memory note) private {
        (bool ok, bytes memory data) = address(submit).call(
            abi.encodeCall(submit.submitNewProposal, (TOKEN, 1, body, "", 1))
        );
        require(!ok, note);
        require(keccak256(data) == keccak256(expected), note);
    }

    function _repeat(bytes1 char, uint256 count) private pure returns (string memory result) {
        bytes memory out = new bytes(count);
        for (uint256 i; i < count; ++i) {
            out[i] = char;
        }
        result = string(out);
    }

    // ============ Helper Functions ============

    function _asSingletonArray(uint256 element) private pure returns (uint256[] memory) {
        uint256[] memory array = new uint256[](1);
        array[0] = element;
        return array;
    }
}
