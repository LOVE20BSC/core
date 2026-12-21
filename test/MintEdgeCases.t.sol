// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Mint} from "../src/Mint.sol";
import {LOVE20Token} from "../src/LOVE20Token.sol";
import {IMintErrors, ProposalRewardStatus} from "../src/interfaces/IMint.sol";
import {ISubmitErrors, ExecutorMode} from "../src/interfaces/ISubmit.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

interface MintVm {
    function expectRevert(bytes calldata data) external;
    function prank(address sender) external;
}

contract MintEdgeCasesTest {
    MintVm constant vm = MintVm(address(uint160(uint256(keccak256("hevm cheat code")))));
    Mint mint;
    LOVE20Token token;
    address constant TARGET = address(0x1234);

    function setupMint(uint256 supply, uint256 maxSupply) internal {
        mint = new Mint(
            address(this),
            address(this),
            address(this),
            address(this),
            address(this),
            5e16,
            1e17,
            1e17
        );
        token = new LOVE20Token("Test", "TST", supply, maxSupply, address(this), address(mint), address(this));
    }

    uint256 public currentPhaseValue = type(uint256).max;

    function reserveRound(uint256 round) internal {
        uint256 phaseBefore = currentPhaseValue;
        currentPhaseValue = round;
        mint.reserveRoundReward(address(token), round);
        currentPhaseValue = phaseBefore;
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

    function totalVoteAmount(address, uint256) external pure returns (uint256) {
        return 100;
    }

    function voteAmountByMemberId(address, uint256, uint256 id) external pure returns (uint256) {
        return id == 1 ? 50 : 0;
    }

    function voteAmountByProposalId(address, uint256, uint256 id) external pure returns (uint256) {
        return id == 1 ? 100 : 0;
    }

    function votedProposalIds(address, uint256, uint256, uint256 limit, bool)
        external
        pure
        returns (uint256[] memory ids, uint256 total)
    {
        total = 1;
        ids = new uint256[](limit == 0 ? 0 : 1);
        if (ids.length > 0) ids[0] = 1;
    }

    function totalVoterBoost(address, uint256) external pure returns (uint256) {
        return 1000;
    }

    function voterBoost(address, uint256, uint256) external pure returns (uint256) {
        return 1000;
    }

    function proposalExecutor(address tokenAddress, uint256 id) external pure returns (address, ExecutorMode) {
        if (id == 0 || id > 1) revert ISubmitErrors.ProposalNotFound(tokenAddress, id);
        return (TARGET, ExecutorMode.NoCallback);
    }

    function addLaunchCount(address, uint256, uint256) external view {
        require(msg.sender == address(mint));
    }

    function issuedLaunchCount(address) external pure returns (uint256) {
        return 0;
    }

    function MAX_LAUNCH_COUNT() external pure returns (uint256) {
        return 1000;
    }

    function LAUNCH_COUNT_THRESHOLD_RATIO() external pure returns (uint256) {
        return 1e16;
    }

    function testConstructorExposesPhase() public {
        setupMint(1000, 10000);
        require(mint.PHASE_ADDRESS() == address(this), "phase injected and exposed");
    }

    function testReserveRejectsZeroAndNonCurrentRounds() public {
        setupMint(1000, 10000);
        currentPhaseValue = 0;
        vm.expectRevert(abi.encodeWithSelector(IMintErrors.RoundNotCurrent.selector, 0, 0));
        mint.reserveRoundReward(address(token), 0);

        currentPhaseValue = 5;
        vm.expectRevert(abi.encodeWithSelector(IMintErrors.RoundNotCurrent.selector, 4, 5));
        mint.reserveRoundReward(address(token), 4);
        vm.expectRevert(abi.encodeWithSelector(IMintErrors.RoundNotCurrent.selector, 6, 5));
        mint.reserveRoundReward(address(token), 6);
    }

    function testSettlementRejectsUnregisteredToken() public {
        setupMint(1000, 10000);
        currentPhaseValue = 5;
        address unregistered = address(0xBEEF);
        vm.expectRevert(abi.encodeWithSelector(IMintErrors.TokenNotRegistered.selector, unregistered));
        mint.cancelUnusedBoostReward(unregistered, 1);

        vm.expectRevert(abi.encodeWithSelector(IMintErrors.TokenNotRegistered.selector, unregistered));
        mint.mintGovReward(unregistered, 1, 1, address(this));
    }

    function testRoundEndedReadsDerivedPhaseDirectly() public {
        setupMint(1000, 10000);
        currentPhaseValue = 5;
        mint.reserveRoundReward(address(token), 5);
        vm.expectRevert(abi.encodeWithSelector(IMintErrors.RoundNotEnded.selector, 5));
        mint.mintGovReward(address(token), 5, 1, address(this));

        currentPhaseValue = 6;
        (uint256 voteReward,) = mint.mintGovReward(address(token), 5, 1, address(this));
        require(voteReward > 0, "round settles once the derived phase advances");
    }

    function testProposalDoubleClaimReverts() public {
        setupMint(1000, 10000);
        reserveRound(1);
        vm.prank(TARGET);
        mint.mintProposalReward(address(token), 1, 1, TARGET);
        vm.prank(TARGET);
        vm.expectRevert(
            abi.encodeWithSelector(IMintErrors.ProposalRewardAlreadyMinted.selector, address(token), 1, 1)
        );
        mint.mintProposalReward(address(token), 1, 1, TARGET);
    }

    function testTotalRewardReservedGetter() public {
        setupMint(1000, 10000);
        require(mint.totalRewardReserved(address(token)) == 0, "initial reserved");
        reserveRound(1);
        uint256 reserved = mint.totalRewardReserved(address(token));
        require(reserved > 0, "reserved at first vote");
        vm.prank(TARGET);
        mint.mintProposalReward(address(token), 1, 1, TARGET);
        require(mint.totalRewardReserved(address(token)) == reserved, "settlement must not reserve again");
    }

    function testGovRewardGetter() public {
        setupMint(1000, 10000);
        require(mint.govReward(address(token), 1) == 0, "initial gov reward");
        reserveRound(1);
        uint256 pool = mint.govReward(address(token), 1);
        require(pool > 0, "gov reward reserved by the first vote");
        mint.mintGovReward(address(token), 1, 1, address(this));
        require(mint.govReward(address(token), 1) == pool, "original gov pool");
    }

    function testProposalRewardGetter() public {
        setupMint(1000, 10000);
        require(mint.proposalReward(address(token), 1) == 0, "initial proposal reward");
        reserveRound(1);
        uint256 pool = mint.proposalReward(address(token), 1);
        require(pool > 0, "proposal reward reserved by the first vote");
        vm.prank(TARGET);
        mint.mintProposalReward(address(token), 1, 1, TARGET);
        require(mint.proposalReward(address(token), 1) == pool, "original proposal pool");
    }

    function testRewardAvailableGetter() public {
        setupMint(1000, 10000);
        uint256 available = mint.rewardAvailable(address(token));
        require(available == 9000, "available matches maxSupply - totalSupply");
    }

    function testProposalMintUnauthorizedReverts() public {
        setupMint(1000, 10000);
        vm.expectRevert(
            abi.encodeWithSelector(IMintErrors.NotProposalExecutor.selector, address(this), TARGET)
        );
        mint.mintProposalReward(address(token), 1, 1, TARGET);
    }

    function testEoaProposalExecutorCanCancelQualifiedRewardDirectly() public {
        setupMint(1000, 10000);
        reserveRound(1);
        currentPhaseValue = 2;

        vm.prank(TARGET);
        mint.cancelProposalReward(address(token), 1, 1);

        (uint256 amount, ProposalRewardStatus status) =
            mint.proposalRewardSettlement(address(token), 1, 1);
        require(amount == 900 && status == ProposalRewardStatus.Cancelled, "EOA executor cancelled directly");
    }

    function testProposalMintRoundNotReadyReverts() public {
        setupMint(1000, 10000);
        vm.prank(TARGET);
        vm.expectRevert(abi.encodeWithSelector(IMintErrors.RoundNotEnded.selector, 0));
        mint.mintProposalReward(address(token), 0, 1, TARGET);
    }

    function testProposalMintUnknownProposalReverts() public {
        setupMint(1000, 10000);
        vm.prank(TARGET);
        vm.expectRevert(abi.encodeWithSelector(ISubmitErrors.ProposalNotFound.selector, address(token), 2));
        mint.mintProposalReward(address(token), 1, 2, TARGET);
    }
}

contract ZeroPhaseVote {
    function PHASE_ADDRESS() external pure returns (address) {
        return address(0);
    }
}
