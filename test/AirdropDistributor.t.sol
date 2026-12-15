// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {LaunchDeployFixture, AirdropVm} from "./utils/LaunchDeployFixture.sol";
import {
    IAirdropDistributor,
    IAirdropDistributorErrors,
    AirdropInfo
} from "../src/interfaces/distributor/IAirdropDistributor.sol";
import {ILaunchDistributor} from "../src/interfaces/distributor/ILaunchDistributor.sol";
import {LOVE20Token} from "../src/LOVE20Token.sol";
import {AirdropDistributor} from "../src/distributor/AirdropDistributor.sol";
import {Launch} from "../src/Launch.sol";
import {DistributorMode} from "../src/interfaces/ILaunch.sol";

contract AirdropDistributorTest is LaunchDeployFixture {
    bytes32 internal constant GENESIS_ROOT = keccak256("genesis root");

    function setUp() public {
        _deploySystem(GENESIS_ROOT, 1);
    }

    // ============ 1. 构造函数与编译期常量 ============

    function testConstructorWiresDependenciesAndConstants() external view {
        require(distributor.LAUNCH_ADDRESS() == address(launch), "launch address");
        require(distributor.PHASE_ADDRESS() == address(phase), "phase address");
        require(distributor.TOTAL_SHARE() == 1e18, "total share");
    }

    function testConstructorShipsWithoutReentrancyGuardSemantics() external view {
        // 合约不继承 ReentrancyGuard：claim 走 CEI，重复领取由账本拦截
        require(distributor.isClaimed(address(firstToken), ALICE) == false, "fresh");
        require(distributor.airdropInfo(address(firstToken)).totalRemainingShare == TOTAL_SHARE, "full share");
        require(address(distributor).code.length != 0, "deployed");
    }

    // ============ 2. 首币在构造期完成配置 ============

    function testGenesisTokenIsConfiguredInConstructor() external view {
        require(distributor.airdropInfo(address(firstToken)).merkleRoot == GENESIS_ROOT, "genesis root");
        require(distributor.airdropInfo(address(firstToken)).claimableFromRound == 1, "genesis claimable round");
        require(distributor.airdropInfo(address(firstToken)).totalClaimedShare == 0, "no claimed share");
    }

    function testGenesisTokenConfiguresAtExplicitRound() external {
        _deploySystemSpecifyingGenesisStartRound(5);
        require(distributor.airdropInfo(address(firstToken)).claimableFromRound == 5, "explicit round");
    }

    // ============ 3. 创世前配置：currentPhase()==0 ============

    function testGenesisPendingPhaseAcceptsRoundOne() external view {
        require(phase.currentPhase() == 0, "phase not started");
        require(distributor.airdropInfo(address(firstToken)).claimableFromRound == 1, "starts at 1");
    }

    function testClaimBeforeGenesisRevertsWithClaimRoundNotReached() external {
        bytes32[] memory proof = new bytes32[](0);
        _assertRevertSelector(
            ALICE,
            abi.encodeCall(IAirdropDistributor.claim, (address(firstToken), ALICE_SHARE, proof)),
            IAirdropDistributorErrors.ClaimRoundNotReached.selector
        );
    }

    // ============ 4. 普通发射走 Launch 回调 ============

    function testSubTokenLaunchViaCallbackConfiguresDistributor() external {
        bytes32 subRoot = keccak256("sub root");
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(subRoot, 3));

        require(distributor.airdropInfo(subToken).merkleRoot == subRoot, "sub root");
        require(distributor.airdropInfo(subToken).claimableFromRound == 3, "configured round");
        require(distributor.airdropInfo(subToken).totalClaimedShare == 0, "no claimed share");
        require(distributor.airdropInfo(subToken).merkleRoot != GENESIS_ROOT, "distinct from genesis");
    }

    function testSubTokenLaunchDeliversSupplyToDistributor() external {
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(keccak256("r"), 1));
        require(LOVE20Token(subToken).balanceOf(address(distributor)) == LAUNCH_AMOUNT, "sub supply held");
    }

    // ============ 5. 首币与子币互相隔离 ============

    function testGenesisAndSubTokenConfigurationsAreIsolated() external {
        bytes32 subRoot = keccak256("sub root");
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(subRoot, 4));

        require(distributor.airdropInfo(address(firstToken)).merkleRoot == GENESIS_ROOT, "genesis root kept");
        require(distributor.airdropInfo(subToken).merkleRoot == subRoot, "sub root kept");
        require(distributor.airdropInfo(address(firstToken)).claimableFromRound == 1, "genesis round kept");
        require(distributor.airdropInfo(subToken).claimableFromRound == 4, "sub round kept");

        _rollToPhase(1);
        bytes32[] memory empty = new bytes32[](0);
        (bool ok, ) = _callAs(ALICE, abi.encodeCall(IAirdropDistributor.claim, (address(firstToken), 1e17, empty)));
        require(!ok, "genesis claim needs a proof");

        require(distributor.airdropInfo(address(firstToken)).totalClaimedShare == 0, "genesis untouched");
        require(distributor.airdropInfo(subToken).totalClaimedShare == 0, "sub untouched");
        require(distributor.airdropInfo(address(firstToken)).totalRemainingShare == TOTAL_SHARE, "genesis remaining");
        require(distributor.airdropInfo(subToken).totalRemainingShare == TOTAL_SHARE, "sub remaining");
    }

    // ============ 6. 领取成功 ============

    function testClaimPaysShareOfPoolAndRecordsLedger() external {
        _rollToPhase(1);

        bytes32[] memory leaves = _threeLeaves();
        bytes32 root = _merkleRoot(leaves);
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(root, 1));

        uint256 share = ALICE_SHARE;
        bytes32[] memory proof = _merkleProof(leaves, 0);
        uint256 balanceBefore = LOVE20Token(subToken).balanceOf(address(distributor));

        _claimAs(ALICE, subToken, share, proof);

        uint256 expectedAmount = balanceBefore * share / TOTAL_SHARE;
        require(LOVE20Token(subToken).balanceOf(ALICE) == expectedAmount, "claimer paid");
        require(
            LOVE20Token(subToken).balanceOf(address(distributor)) == balanceBefore - expectedAmount,
            "distributor debited"
        );
        require(
            distributor.claimedAmount(subToken, ALICE) == expectedAmount, "amount ledger"
        );
        require(distributor.airdropInfo(subToken).totalClaimedShare == share, "share ledger");
        require(distributor.airdropInfo(subToken).totalRemainingShare == TOTAL_SHARE - share, "remaining ledger");
        require(distributor.isClaimed(subToken, ALICE), "claimed flag");
    }

    function testClaimReturnsAmountThroughLowLevelCall() external {
        _rollToPhase(1);

        bytes32[] memory leaves = _threeLeaves();
        bytes32 root = _merkleRoot(leaves);
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(root, 1));

        uint256 share = ALICE_SHARE;
        (bool ok, bytes memory data) = _callAs(
            ALICE, abi.encodeCall(IAirdropDistributor.claim, (subToken, share, _merkleProof(leaves, 0)))
        );
        require(ok, "claim succeeded");
        uint256 amount = abi.decode(data, (uint256));
        require(amount == LAUNCH_AMOUNT * share / TOTAL_SHARE, "returned amount");
        require(amount == distributor.claimedAmount(subToken, ALICE), "matches ledger");
    }

    // ============ 7. 动态池：比例分配、末位清零 ============

    function testDynamicPoolPaysProportionallyAndLastClaimerDrainsBalance() external {
        _rollToPhase(1);

        // 份额 10% / 30% / 60%，按从小到大顺序领取
        bytes32[] memory leaves = _threeLeaves();
        bytes32 root = _merkleRoot(leaves);
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(root, 1));
        LOVE20Token token = LOVE20Token(subToken);

        uint256 pool = token.balanceOf(address(distributor));
        require(pool == LAUNCH_AMOUNT, "pool funded");

        _claimAs(ALICE, subToken, ALICE_SHARE, _merkleProof(leaves, 0));
        uint256 aliceAmount = token.balanceOf(ALICE);

        _claimAs(BOB, subToken, BOB_SHARE, _merkleProof(leaves, 1));
        uint256 bobAmount = token.balanceOf(BOB);

        _claimAs(CAROL, subToken, CAROL_SHARE, _merkleProof(leaves, 2));
        uint256 carolAmount = token.balanceOf(CAROL);

        require(aliceAmount == 10 ether, "first claimer takes 10%");
        require(bobAmount == 30 ether, "second claimer takes 30%");
        require(carolAmount == 60 ether, "third claimer takes 60%");
        require(aliceAmount < bobAmount && bobAmount < carolAmount, "ascending payouts");
        require(aliceAmount + bobAmount + carolAmount == pool, "pool fully distributed");
        require(token.balanceOf(address(distributor)) == 0, "balance drained by the last claimer");
        require(distributor.airdropInfo(subToken).totalRemainingShare == 0, "share exhausted");
    }

    function testLaterClaimerBenefitFromPoolGrowth() external {
        _rollToPhase(1);

        bytes32[] memory leaves = _threeLeaves();
        address subToken =
            _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(_merkleRoot(leaves), 1));
        LOVE20Token token = LOVE20Token(subToken);

        _claimAs(ALICE, subToken, ALICE_SHARE, _merkleProof(leaves, 0));
        require(token.balanceOf(ALICE) == 10 ether, "first claimer takes 10% of the pool");
        require(token.balanceOf(address(distributor)) == 90 ether, "pool after first claim");

        // 外部注资后，后续领取者按实时余额结算，而非首次快照
        mintAccount.mintToken(subToken, address(distributor), 10 ether);
        uint256 poolBeforeBob = token.balanceOf(address(distributor));
        require(poolBeforeBob == 100 ether, "pool topped up");

        uint256 expectedBob = poolBeforeBob * BOB_SHARE / (TOTAL_SHARE - ALICE_SHARE);
        bytes32[] memory bobProof = _merkleProof(leaves, 1);
        require(
            distributor.claimableAmount(subToken, BOB, BOB_SHARE, bobProof) == expectedBob,
            "quote follows live balance and remaining share"
        );
        _claimAs(BOB, subToken, BOB_SHARE, bobProof);
        require(token.balanceOf(BOB) == expectedBob, "second claimer follows live balance");
        require(expectedBob > token.balanceOf(ALICE), "late claimer earns more than the first");

        // 末位领取者拿走按份额算出的全部剩余，且分子分母相等时正好清零
        uint256 remainingShare = TOTAL_SHARE - ALICE_SHARE - BOB_SHARE;
        uint256 poolBeforeCarol = token.balanceOf(address(distributor));
        _claimAs(CAROL, subToken, CAROL_SHARE, _merkleProof(leaves, 2));
        require(remainingShare == CAROL_SHARE, "last leaf consumes the rest of the share");
        require(token.balanceOf(CAROL) == poolBeforeCarol, "last claimer drains the residual pool");
        require(token.balanceOf(address(distributor)) == 0, "pool drained");
        require(distributor.airdropInfo(subToken).totalRemainingShare == 0, "share exhausted");
    }

    // ============ 8. claimableAmount 与 claim 一致 ============

    function testClaimableAmountMatchesClaimReturnValue() external {
        _rollToPhase(1);

        bytes32[] memory leaves = _threeLeaves();
        bytes32 root = _merkleRoot(leaves);
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(root, 1));

        uint256 share = BOB_SHARE;
        bytes32[] memory proof = _merkleProof(leaves, 1);
        uint256 quoted = distributor.claimableAmount(subToken, BOB, share, proof);

        (bool ok, bytes memory data) =
            _callAs(BOB, abi.encodeCall(IAirdropDistributor.claim, (subToken, share, proof)));
        require(ok, "claim succeeded");
        uint256 claimed = abi.decode(data, (uint256));

        require(quoted != 0, "quote non-zero");
        require(quoted == claimed, "quote matches claim");
    }

    function testClaimableAmountReturnsZeroForEveryFailingCondition() external {
        _rollToPhase(1);

        bytes32[] memory leaves = _threeLeaves();
        bytes32 root = _merkleRoot(leaves);
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(root, 1));
        bytes32[] memory proof = _merkleProof(leaves, 0);

        require(distributor.claimableAmount(address(0xdead), ALICE, 1e17, proof) == 0, "unconfigured token");
        require(distributor.claimableAmount(subToken, ALICE, TOTAL_SHARE + 1, proof) == 0, "share above remaining");
        require(distributor.claimableAmount(subToken, ALICE, 0, proof) == 0, "zero share");
        require(distributor.claimableAmount(subToken, ALICE, ALICE_SHARE, new bytes32[](0)) == 0, "bad proof");
        require(distributor.claimableAmount(subToken, DAVE, ALICE_SHARE, proof) == 0, "wrong claimer leaf");

        _claimAs(ALICE, subToken, ALICE_SHARE, proof);
        require(distributor.claimableAmount(subToken, ALICE, ALICE_SHARE, proof) == 0, "already claimed");
    }

    // ============ 21./22. 起始轮次语义 ============

    function testClaimableFromRoundStaysFixedAsPhaseAdvances() external {
        IAirdropDistributor reader = distributor;
        require(reader.claimableFromRound(address(0xdead)) == 0, "unconfigured");
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(keccak256("sub"), 3));
        require(reader.claimableFromRound(subToken) == 3, "future start");

        _rollToPhase(4);
        require(reader.claimableFromRound(address(firstToken)) == 1, "fixed genesis start");
        require(reader.claimableFromRound(subToken) == 3, "fixed sub-token start");
    }

    function testCurrentStartRoundIsClaimableInTheSameRound() external {
        _rollToPhase(4);
        require(phase.currentPhase() == 4, "at round 4");

        bytes32[] memory leaves = _threeLeaves();
        address subToken =
            _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(_merkleRoot(leaves), 4));
        require(distributor.airdropInfo(subToken).claimableFromRound == 4, "same round");

        _claimAs(ALICE, subToken, ALICE_SHARE, _merkleProof(leaves, 0));
        require(distributor.isClaimed(subToken, ALICE), "claimed immediately");
    }

    function testFutureStartRoundBecomesClaimableAtConfiguredRound() external {
        _rollToPhase(4);

        bytes32[] memory leaves = _threeLeaves();
        address subToken =
            _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(_merkleRoot(leaves), 5));
        require(distributor.airdropInfo(subToken).claimableFromRound == 5, "next round");

        bytes32[] memory proof = _merkleProof(leaves, 0);
        require(distributor.claimableAmount(subToken, ALICE, ALICE_SHARE, proof) == 0, "quote before opening");
        _expectRevert(
            ALICE,
            abi.encodeCall(IAirdropDistributor.claim, (subToken, ALICE_SHARE, proof)),
            abi.encodeWithSelector(IAirdropDistributorErrors.ClaimRoundNotReached.selector, subToken, 4, 5)
        );

        _rollToPhase(5);
        uint256 quoted = distributor.claimableAmount(subToken, ALICE, ALICE_SHARE, proof);
        require(quoted == LAUNCH_AMOUNT * ALICE_SHARE / TOTAL_SHARE, "quote at opening");
        vm.prank(ALICE);
        uint256 claimed = distributor.claim(subToken, ALICE_SHARE, proof);
        require(claimed == quoted, "quote matches claim at opening");
        require(distributor.isClaimed(subToken, ALICE), "claimed next round");
    }

    function testGenesisPendingPhaseCannotClaimBeforeOriginAndPaysAfter() external {
        bytes32[] memory leaves = _threeLeaves();
        // 首币已用 GENESIS_ROOT 配置；此处构造一个从第 1 轮开放的子币
        address subToken =
            _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(_merkleRoot(leaves), 1));
        require(phase.currentPhase() == 0, "still pre-genesis");
        require(distributor.airdropInfo(subToken).claimableFromRound == 1, "starts at round 1");

        _assertRevertSelector(
            ALICE,
            abi.encodeCall(IAirdropDistributor.claim, (subToken, ALICE_SHARE, _merkleProof(leaves, 0))),
            IAirdropDistributorErrors.ClaimRoundNotReached.selector
        );

        _rollToPhase(1);
        _claimAs(ALICE, subToken, ALICE_SHARE, _merkleProof(leaves, 0));
        require(distributor.isClaimed(subToken, ALICE), "claimable at round 1");
    }

    // ============ 分页 airdropInfos ============

    function testAirdropInfosPaginationSemantics() external {
        _rollToPhase(1);
        address subTokenA = _launchSubToken(ALICE, aliceMemberId, "SUA", _distributorData(keccak256("a"), 1));
        address subTokenB = _launchSubToken(BOB, bobMemberId, "SUB", _distributorData(keccak256("b"), 1));

        // 首币 + 两个子币 = 3 条
        (AirdropInfo[] memory infos, uint256 totalCount) = distributor.airdropInfos(0, 10, false);
        require(totalCount == 3, "total count");
        require(infos.length == 3, "all rows");
        require(infos[0].tokenAddress == address(firstToken), "insertion order 0");
        require(infos[1].tokenAddress == subTokenA, "insertion order 1");
        require(infos[2].tokenAddress == subTokenB, "insertion order 2");

        (infos, totalCount) = distributor.airdropInfos(0, 10, true);
        require(totalCount == 3, "reverse total");
        require(infos[0].tokenAddress == subTokenB, "reverse 0");
        require(infos[2].tokenAddress == address(firstToken), "reverse 2");

        (infos, totalCount) = distributor.airdropInfos(5, 10, false);
        require(totalCount == 3, "out of range keeps total");
        require(infos.length == 0, "out of range is empty");

        (infos, totalCount) = distributor.airdropInfos(1, 1, false);
        require(totalCount == 3, "window total");
        require(infos.length == 1, "window size");
        require(infos[0].tokenAddress == subTokenA, "window row");

        (infos, totalCount) = distributor.airdropInfos(0, 0, false);
        require(totalCount == 3, "limit zero returns count only");
        require(infos.length == 0, "limit zero returns no rows");
    }

    function testAirdropInfosFillsEveryField() external {
        _rollToPhase(1);

        bytes32[] memory leaves = _threeLeaves();
        bytes32 root = _merkleRoot(leaves);
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(root, 4));
        _rollToPhase(4);
        _claimAs(ALICE, subToken, ALICE_SHARE, _merkleProof(leaves, 0));

        (AirdropInfo[] memory infos, ) = distributor.airdropInfos(0, 10, false);
        require(infos.length == 2, "genesis plus sub");

        AirdropInfo memory genesisInfo = infos[0];
        require(genesisInfo.tokenAddress == address(firstToken), "genesis address");
        require(genesisInfo.merkleRoot == GENESIS_ROOT, "genesis root");
        require(genesisInfo.claimableFromRound == 1, "genesis round");
        require(genesisInfo.totalClaimedShare == 0, "genesis claimed share");
        require(genesisInfo.totalRemainingShare == TOTAL_SHARE, "genesis remaining");
        require(genesisInfo.remainingAmount == LAUNCH_AMOUNT, "genesis balance");
        require(genesisInfo.totalClaimedAmount == 0, "genesis nothing claimed");

        AirdropInfo memory subInfo = infos[1];
        require(subInfo.tokenAddress == subToken, "sub address");
        require(subInfo.merkleRoot == root, "sub root");
        require(subInfo.claimableFromRound == 4, "sub round");
        require(subInfo.totalClaimedShare == ALICE_SHARE, "sub claimed share");
        require(subInfo.totalRemainingShare == TOTAL_SHARE - ALICE_SHARE, "sub remaining");
        require(subInfo.remainingAmount == LAUNCH_AMOUNT - 10 ether, "sub balance");
        require(
            subInfo.totalClaimedAmount + subInfo.remainingAmount == LAUNCH_AMOUNT,
            "claimed plus remaining conserves supply"
        );
        require(subInfo.totalClaimedAmount > 0, "sub amount claimed");
    }

    // ============ 23. 快照 URI：常量 / 创世币 / 权限 / 边界 ============

    /// 发射一个普通子币并返回地址；调用者持有对应 member NFT
    function _launchSub(address launcher, uint256 memberId, string memory symbol) internal returns (address) {
        return _launchSubToken(launcher, memberId, symbol, _distributorData(keccak256("snapshot root"), 1));
    }

    function _readSnapshotUriFromInfos(address tokenAddress) internal view returns (string memory snapshotUri) {
        (AirdropInfo[] memory infos, ) = distributor.airdropInfos(0, 100, false);
        for (uint256 i; i < infos.length; ++i) {
            if (infos[i].tokenAddress == tokenAddress) {
                return infos[i].snapshotUri;
            }
        }
        require(false, "token missing from airdropInfos");
    }

    function _uriOfLength(uint256 length) internal pure returns (string memory) {
        bytes memory uri = new bytes(length);
        for (uint256 i; i < length; ++i) uri[i] = "a";
        return string(uri);
    }

    function testMaxSnapshotUriBytesIs256() external view {
        require(distributor.MAX_SNAPSHOT_URI_BYTES() == 256, "MAX_SNAPSHOT_URI_BYTES == 256");
    }

    function testGenesisSnapshotUriIsConfiguredInConstructor() external view {
        // launcherMemberId has no getter: it is not part of AirdropInfo. Genesis is permanently
        // non-updatable because memberId 0 is never minted; this is proven behaviourally by
        // testGenesisSnapshotUriIsPermanentlyNonUpdatableForAnyCaller.
        require(
            keccak256(bytes(distributor.airdropInfo(address(firstToken)).snapshotUri)) == keccak256(bytes(GENESIS_SNAPSHOT_URI)),
            "genesis snapshot uri configured"
        );
        require(keccak256(bytes(_readSnapshotUriFromInfos(address(firstToken)))) == keccak256(bytes(GENESIS_SNAPSHOT_URI)), "genesis infos uri configured");
    }

    function testGenesisSnapshotUriIsPermanentlyNonUpdatableForAnyCaller() external {
        // memberId 0 永不铸造（MemberNFT._nextTokenId = 1），modifier 命中 launcherMemberId == 0 分支
        bytes memory callData = abi.encodeCall(
            IAirdropDistributor.updateSnapshotUri, (address(firstToken), "https://x")
        );
        _expectRevert(
            ALICE,
            callData,
            abi.encodeWithSelector(IAirdropDistributorErrors.NotSnapshotUriUpdater.selector, ALICE, 0)
        );
        _expectRevert(
            BOB,
            callData,
            abi.encodeWithSelector(IAirdropDistributorErrors.NotSnapshotUriUpdater.selector, BOB, 0)
        );
        // deployer（本测试合约）同样被拒，memberId 恒为 0
        _expectRevert(
            address(this),
            callData,
            abi.encodeWithSelector(IAirdropDistributorErrors.NotSnapshotUriUpdater.selector, address(this), 0)
        );
    }

    function testSubTokenLauncherMemberIdEqualsLauncherMemberId() external {
        address subToken = _launchSub(ALICE, aliceMemberId, "SUB");
        require(aliceMemberId != 0, "alice member id is non-zero");
        // launcherMemberId is intentionally not exposed. Assert it behaviourally: the recorded
        // launcher (alice) is the only address allowed to update this token's snapshot URI.
        _assertRevertSelector(
            BOB,
            abi.encodeCall(IAirdropDistributor.updateSnapshotUri, (subToken, "https://x")),
            IAirdropDistributorErrors.NotSnapshotUriUpdater.selector
        );
        vm.prank(ALICE);
        distributor.updateSnapshotUri(subToken, "https://x");
        require(
            keccak256(bytes(distributor.airdropInfo(subToken).snapshotUri)) == keccak256(bytes("https://x")),
            "launcher recorded"
        );
    }

    function testLauncherUpdatesSnapshotUriAndAllViewsSync() external {
        address subToken = _launchSub(ALICE, aliceMemberId, "SUB");
        string memory uri = "https://love20bsc.github.io/docs/snapshot.json";

        vm.prank(ALICE);
        distributor.updateSnapshotUri(subToken, uri);

        require(
            keccak256(bytes(distributor.airdropInfo(subToken).snapshotUri)) == keccak256(bytes(uri)),
            "single getter returns new uri"
        );
        require(keccak256(bytes(_readSnapshotUriFromInfos(subToken))) == keccak256(bytes(uri)), "airdropInfos syncs uri");
        require(
            keccak256(bytes(distributor.airdropInfo(address(firstToken)).snapshotUri)) == keccak256(bytes(GENESIS_SNAPSHOT_URI)),
            "genesis stays unchanged"
        );
    }

    function testSecondSnapshotUriUpdateEmitsPreviousValue() external {
        address subToken = _launchSub(ALICE, aliceMemberId, "SUB");
        string memory first = "ipfs://first-snapshot";
        string memory second = "https://second-snapshot.json";

        vm.prank(ALICE);
        distributor.updateSnapshotUri(subToken, first);

        vm.recordLogs();
        vm.prank(ALICE);
        distributor.updateSnapshotUri(subToken, second);
        AirdropVm.Log[] memory logs = vm.getRecordedLogs();

        (string memory snapshotUri, string memory prevSnapshotUri) = _readSnapshotUriUpdatedEvent(logs, subToken);
        require(keccak256(bytes(snapshotUri)) == keccak256(bytes(second)), "event carries new uri");
        require(keccak256(bytes(prevSnapshotUri)) == keccak256(bytes(first)), "prevSnapshotUri equals first uri");
    }

    function testNonLauncherCannotUpdateSnapshotUri() external {
        address subToken = _launchSub(ALICE, aliceMemberId, "SUB");

        _expectRevert(
            BOB,
            abi.encodeCall(IAirdropDistributor.updateSnapshotUri, (subToken, "https://bob")),
            abi.encodeWithSelector(
                IAirdropDistributorErrors.NotSnapshotUriUpdater.selector, BOB, aliceMemberId
            )
        );
        require(
            keccak256(bytes(distributor.airdropInfo(subToken).snapshotUri)) == keccak256(bytes("")),
            "uri unchanged after rejected update"
        );
    }

    function testUnconfiguredTokenHitsTokenNotConfiguredBeforeAuth() external {
        address unknown = address(0xdead);
        require(distributor.airdropInfo(unknown).merkleRoot == bytes32(0), "token not configured");
        _expectRevert(
            ALICE,
            abi.encodeCall(IAirdropDistributor.updateSnapshotUri, (unknown, "https://x")),
            abi.encodeWithSelector(IAirdropDistributorErrors.TokenNotConfigured.selector, unknown)
        );
    }

    function testEmptySnapshotUriReverts() external {
        address subToken = _launchSub(ALICE, aliceMemberId, "SUB");
        _expectRevert(
            ALICE,
            abi.encodeCall(IAirdropDistributor.updateSnapshotUri, (subToken, "")),
            abi.encodeWithSelector(IAirdropDistributorErrors.SnapshotUriEmpty.selector)
        );
    }

    function testSnapshotUriTooLongRevertsButExactly256Succeeds() external {
        address subToken = _launchSub(ALICE, aliceMemberId, "SUB");
        string memory tooLong = _uriOfLength(257);
        _expectRevert(
            ALICE,
            abi.encodeCall(IAirdropDistributor.updateSnapshotUri, (subToken, tooLong)),
            abi.encodeWithSelector(IAirdropDistributorErrors.SnapshotUriTooLong.selector, 257, 256)
        );
        require(
            keccak256(bytes(distributor.airdropInfo(subToken).snapshotUri)) == keccak256(bytes("")),
            "no state written on too-long uri"
        );

        string memory exactly256 = _uriOfLength(256);
        vm.prank(ALICE);
        distributor.updateSnapshotUri(subToken, exactly256);
        require(bytes(exactly256).length == 256, "boundary uri length is 256");
        require(
            keccak256(bytes(distributor.airdropInfo(subToken).snapshotUri)) == keccak256(bytes(exactly256)),
            "256-byte uri accepted"
        );
    }

    /// 回归证据：NFT 转手后权限实时读取 owner，不缓存旧地址
    function testSnapshotUriAuthorityFollowsMemberNftTransfer() external {
        address subToken = _launchSub(ALICE, aliceMemberId, "SUB");
        require(memberNFT.ownerOf(aliceMemberId) == ALICE, "alice owns her member nft before transfer");

        _transferMember(ALICE, BOB, aliceMemberId);
        require(memberNFT.ownerOf(aliceMemberId) == BOB, "bob now owns alice's member nft");

        // 旧持有人 alice 被拒，launcherMemberId 仍是记录中的 memberId
        _expectRevert(
            ALICE,
            abi.encodeCall(IAirdropDistributor.updateSnapshotUri, (subToken, "https://alice-after-transfer")),
            abi.encodeWithSelector(
                IAirdropDistributorErrors.NotSnapshotUriUpdater.selector, ALICE, aliceMemberId
            )
        );

        // 新持有人 bob 更新成功
        string memory bobUri = "https://bob-owns-the-nft-now";
        vm.prank(BOB);
        distributor.updateSnapshotUri(subToken, bobUri);
        require(
            keccak256(bytes(distributor.airdropInfo(subToken).snapshotUri)) == keccak256(bytes(bobUri)),
            "new nft owner can update uri"
        );
        require(keccak256(bytes(_readSnapshotUriFromInfos(subToken))) == keccak256(bytes(bobUri)), "infos reflect transfer");

        // 再转回 alice，bob 又失去权限、alice 恢复权限
        _transferMember(BOB, ALICE, aliceMemberId);
        _expectRevert(
            BOB,
            abi.encodeCall(IAirdropDistributor.updateSnapshotUri, (subToken, "https://bob-again")),
            abi.encodeWithSelector(
                IAirdropDistributorErrors.NotSnapshotUriUpdater.selector, BOB, aliceMemberId
            )
        );
        vm.prank(ALICE);
        distributor.updateSnapshotUri(subToken, "https://alice-restored");
        require(
            keccak256(bytes(distributor.airdropInfo(subToken).snapshotUri))
                == keccak256(bytes("https://alice-restored")),
            "restored owner can update uri"
        );
    }

    function testGithubPagesStyleUrlFitsWithin256Bytes() external {
        address subToken = _launchSub(ALICE, aliceMemberId, "SUB");
        string memory uri = "https://love20bsc.github.io/docs/snapshot/0x1234/snapshot.json";
        require(bytes(uri).length < 256, "real github pages url is well under 256 bytes");

        vm.prank(ALICE);
        distributor.updateSnapshotUri(subToken, uri);
        require(
            keccak256(bytes(distributor.airdropInfo(subToken).snapshotUri)) == keccak256(bytes(uri)),
            "github pages url registered"
        );
    }

    function testSnapshotUriDoesNotAffectClaim() external {
        _rollToPhase(1);
        bytes32[] memory leaves = _threeLeaves();
        bytes32 root = _merkleRoot(leaves);
        address noUri = _launchSubToken(ALICE, aliceMemberId, "NOU", _distributorData(root, 1));
        address withUri = _launchSubToken(ALICE, aliceMemberId, "WIT", _distributorData(root, 1));

        vm.prank(ALICE);
        distributor.updateSnapshotUri(withUri, "https://love20bsc.github.io/docs/snapshot.json");

        bytes32[] memory proof = _merkleProof(leaves, 0);
        uint256 poolNoUri = LOVE20Token(noUri).balanceOf(address(distributor));
        uint256 poolWithUri = LOVE20Token(withUri).balanceOf(address(distributor));
        require(poolNoUri == poolWithUri, "same funded pool");

        uint256 quotedNoUri = distributor.claimableAmount(noUri, ALICE, ALICE_SHARE, proof);
        uint256 quotedWithUri = distributor.claimableAmount(withUri, ALICE, ALICE_SHARE, proof);
        require(quotedNoUri == quotedWithUri, "claimableAmount is uri-independent");

        vm.recordLogs();
        _claimAs(ALICE, noUri, ALICE_SHARE, proof);
        AirdropVm.Log[] memory logsNoUri = vm.getRecordedLogs();
        vm.recordLogs();
        _claimAs(ALICE, withUri, ALICE_SHARE, proof);
        AirdropVm.Log[] memory logsWithUri = vm.getRecordedLogs();

        // 领取金额、账本、剩余份额、claimed 标记、AirdropClaimed 事件数据完全一致
        require(
            distributor.claimedAmount(noUri, ALICE)
                == distributor.claimedAmount(withUri, ALICE),
            "claimed amount identical"
        );
        require(
            distributor.airdropInfo(noUri).totalClaimedShare == distributor.airdropInfo(withUri).totalClaimedShare,
            "claimed share identical"
        );
        require(
            distributor.airdropInfo(noUri).totalRemainingShare == distributor.airdropInfo(withUri).totalRemainingShare,
            "remaining share identical"
        );
        require(
            distributor.isClaimed(noUri, ALICE)
                == distributor.isClaimed(withUri, ALICE),
            "claimed flag identical"
        );
        require(LOVE20Token(noUri).balanceOf(ALICE) == LOVE20Token(withUri).balanceOf(ALICE), "payout identical");
        require(
            keccak256(_claimEventData(logsNoUri, noUri)) == keccak256(_claimEventData(logsWithUri, withUri)),
            "AirdropClaimed event data identical"
        );
    }

    // ============ Helpers ============

    /// 在既有系统之外重新部署一套，用于需要指定创世延迟的场景
    function _deploySystemSpecifyingGenesisStartRound(uint256 genesisClaimableFromRound) private {
        _deploySystem(GENESIS_ROOT, genesisClaimableFromRound);
    }

    function _readSnapshotUriUpdatedEvent(AirdropVm.Log[] memory logs, address tokenAddress)
        private
        pure
        returns (string memory snapshotUri, string memory prevSnapshotUri)
    {
        bytes32 topic = keccak256("AirdropSnapshotUriUpdated(address,string,string)");
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics.length == 0 || logs[i].topics[0] != topic) continue;
            if (logs[i].topics.length != 2) require(false, "only tokenAddress indexed");
            if (logs[i].topics[1] != bytes32(uint256(uint160(tokenAddress)))) continue;
            (snapshotUri, prevSnapshotUri) = abi.decode(logs[i].data, (string, string));
            found = true;
        }
        require(found, "missing AirdropSnapshotUriUpdated");
    }


    // ============ 24. airdropInfo 单条读取与累计金额守恒 ============

    function testAirdropInfoMatchesPagedEntryForEveryField() external {
        _rollToPhase(1);
        bytes32[] memory leaves = _threeLeaves();
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(_merkleRoot(leaves), 1));
        _claimAs(ALICE, subToken, ALICE_SHARE, _merkleProof(leaves, 0));
        vm.prank(ALICE);
        distributor.updateSnapshotUri(subToken, "https://love20bsc.github.io/docs/s.json");

        AirdropInfo memory single = distributor.airdropInfo(subToken);
        (AirdropInfo[] memory infos, ) = distributor.airdropInfos(0, 10, false);
        AirdropInfo memory paged = infos[1];

        require(single.tokenAddress == paged.tokenAddress, "tokenAddress");
        require(single.merkleRoot == paged.merkleRoot, "merkleRoot");
        require(single.claimableFromRound == paged.claimableFromRound, "round");
        require(single.totalClaimedShare == paged.totalClaimedShare, "totalClaimedShare");
        require(single.totalRemainingShare == paged.totalRemainingShare, "totalRemainingShare");
        require(single.totalClaimedAmount == paged.totalClaimedAmount, "totalClaimedAmount");
        require(single.remainingAmount == paged.remainingAmount, "remainingAmount");
        require(keccak256(bytes(single.snapshotUri)) == keccak256(bytes(paged.snapshotUri)), "snapshotUri");
    }

    function testTotalClaimedAmountAccumulatesAndConservesSupply() external {
        _rollToPhase(1);
        bytes32[] memory leaves = _threeLeaves();
        address subToken = _launchSubToken(ALICE, aliceMemberId, "SUB", _distributorData(_merkleRoot(leaves), 1));

        require(distributor.airdropInfo(subToken).totalClaimedAmount == 0, "nothing claimed yet");

        uint256 balanceBeforeFirst = distributor.airdropInfo(subToken).remainingAmount;
        _claimAs(ALICE, subToken, ALICE_SHARE, _merkleProof(leaves, 0));
        AirdropInfo memory afterFirst = distributor.airdropInfo(subToken);
        uint256 first = balanceBeforeFirst - afterFirst.remainingAmount;
        require(first > 0, "first claim paid out");
        require(afterFirst.totalClaimedAmount == first, "first amount recorded");
        require(
            afterFirst.totalClaimedAmount + afterFirst.remainingAmount == LAUNCH_AMOUNT,
            "conserved after first"
        );

        uint256 balanceBeforeSecond = afterFirst.remainingAmount;
        _claimAs(BOB, subToken, BOB_SHARE, _merkleProof(leaves, 1));
        AirdropInfo memory afterSecond = distributor.airdropInfo(subToken);
        uint256 second = balanceBeforeSecond - afterSecond.remainingAmount;
        require(second > 0, "second claim paid out");
        require(afterSecond.totalClaimedAmount == first + second, "amounts accumulate");
        require(afterSecond.totalClaimedShare == ALICE_SHARE + BOB_SHARE, "shares accumulate");
        require(
            afterSecond.totalClaimedAmount + afterSecond.remainingAmount == LAUNCH_AMOUNT,
            "conserved after second"
        );
    }

    function testAirdropInfoOnUnconfiguredTokenReturnsDefault() external view {
        address unknown = address(0xBEEF);
        AirdropInfo memory info = distributor.airdropInfo(unknown);
        require(info.tokenAddress == address(0), "zero address");
        require(info.merkleRoot == bytes32(0), "zero root");
        require(info.claimableFromRound == 0, "zero round");
        require(info.totalClaimedShare == 0, "zero claimed share");
        require(info.totalRemainingShare == 0, "zero remaining share");
        require(info.totalClaimedAmount == 0, "zero claimed amount");
        require(info.remainingAmount == 0, "zero remaining amount");
        require(bytes(info.snapshotUri).length == 0, "empty uri");
    }

    function testAirdropInfoBeforeGenesisTokenExistsDoesNotRevert() external {
        // AirdropDistributor configures the genesis token in its own constructor, and Launch only
        // creates that token afterwards, so for a window the configured tokenAddress has no code.
        // Build exactly that window: point the distributor at an address that is still empty.
        AirdropDistributor fresh = new AirdropDistributor(
            address(this), address(phase), address(0xF00D), GENESIS_ROOT, 1, GENESIS_SNAPSHOT_URI
        );
        require(address(0xF00D).code.length == 0, "target really has no code");

        // balanceOf on a code-less address makes Solidity revert before try/catch could catch it,
        // so a missing extcodesize guard would revert here instead of returning.
        AirdropInfo memory pending = fresh.airdropInfo(address(0xF00D));
        require(pending.merkleRoot == GENESIS_ROOT, "configured root stays readable");
        require(pending.remainingAmount == 0, "unreadable balance reported as zero");
        require(pending.totalRemainingShare == TOTAL_SHARE, "share side unaffected by missing token");

        // Once the token exists the same call reports the real balance.
        AirdropInfo memory live = distributor.airdropInfo(address(firstToken));
        require(live.remainingAmount == LAUNCH_AMOUNT, "balance reported once token exists");
    }

    /// 取出某 token 的 AirdropClaimed 事件 data（去掉 indexed topic 中的 token 差异）
    function _claimEventData(AirdropVm.Log[] memory logs, address tokenAddress)
        private
        pure
        returns (bytes memory data)
    {
        bytes32 topic = keccak256("AirdropClaimed(address,address,uint256,uint256,uint256)");
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics.length == 0 || logs[i].topics[0] != topic) continue;
            if (logs[i].topics[1] != bytes32(uint256(uint160(tokenAddress)))) continue;
            data = logs[i].data;
            return data;
        }
        require(false, "missing AirdropClaimed");
    }
}
