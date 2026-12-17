// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {Launch} from "../src/Launch.sol";
import {ILaunch, ILaunchErrors, LaunchInitParams, DistributorMode} from "../src/interfaces/ILaunch.sol";
import {ILaunchDistributor} from "../src/interfaces/distributor/ILaunchDistributor.sol";
import {LOVE20Token} from "../src/LOVE20Token.sol";
import {MemberNFT} from "../src/MemberNFT.sol";
import {IMemberNFTErrors} from "../src/interfaces/IMemberNFT.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

error DistributorCallbackFailed();

interface Vm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory logs);
    function getNonce(address account) external view returns (uint256);
    function computeCreateAddress(address deployer, uint256 nonce) external view returns (address);
    function expectRevert(bytes calldata revertData) external;
}

/// 模拟终端用户：持有 MemberNFT，并以自身身份发起被测调用
contract Caller {
    function forward(address target, bytes calldata data) external returns (bool, bytes memory) {
        return target.call(data);
    }

    function approveToken(address token, address spender, uint256 amount) external {
        IERC20(token).approve(spender, amount);
    }

    function mintMember(MemberNFT memberNFT, string calldata name) external returns (uint256 id, uint256 cost) {
        return memberNFT.mint(name);
    }

    function transferMember(MemberNFT memberNFT, address to, uint256 id) external {
        memberNFT.transferFrom(address(this), to, id);
    }

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return bytes4(keccak256("onERC721Received(address,address,uint256,bytes)"));
    }
}

/// 模拟 Mint：唯一被授权调用 addLaunchCount 的地址
contract MintAccount {
    function addLaunchCount(Launch launch, address tokenAddress, uint256 memberId, uint256 count) external {
        launch.addLaunchCount(tokenAddress, memberId, count);
    }

    function forward(address target, bytes calldata data) external returns (bool, bytes memory) {
        return target.call(data);
    }
}

/// 模拟需要回调的社区分发方
contract CallbackDistributor {
    address public lastTokenAddress;
    address public lastParentTokenAddress;
    uint256 public lastLauncherMemberId;
    bytes public lastData;
    uint256 public callCount;
    bool public rejectNextCall;

    // 回调发生时刻的 Launch / 代币观测值，用于验证外部调用的时机
    Launch public probe;
    bool public observedRegistered;
    uint256 public observedLaunchCount;
    uint256 public observedBalance;
    uint256 public observedDistributorTotal;
    address public observedTokenDistributor;

    function setRejectNextCall(bool value) external {
        rejectNextCall = value;
    }

    function setProbe(Launch value) external {
        probe = value;
    }

    function onTokenLaunched(
        address tokenAddress,
        address parentTokenAddress,
        uint256 launcherMemberId,
        bytes calldata data
    ) external {
        if (rejectNextCall) revert DistributorCallbackFailed();
        lastTokenAddress = tokenAddress;
        lastParentTokenAddress = parentTokenAddress;
        lastLauncherMemberId = launcherMemberId;
        lastData = data;
        if (address(probe) != address(0)) {
            observedRegistered = probe.isLOVE20Token(tokenAddress);
            observedLaunchCount = probe.remainingLaunchCount(parentTokenAddress, launcherMemberId);
            observedBalance = IERC20(tokenAddress).balanceOf(address(this));
            (, observedDistributorTotal) = probe.tokensByDistributor(address(this), 0, 0, false);
            observedTokenDistributor = probe.distributorByTokenAddress(tokenAddress);
        }
        callCount += 1;
    }
}

/// 带同名 getter 的无关合约：登记判定不得读取代币合约
contract FakeToken {
    address public PARENT_TOKEN_ADDRESS;
    string public symbol;

    constructor(address parentTokenAddress_, string memory symbol_) {
        PARENT_TOKEN_ADDRESS = parentTokenAddress_;
        symbol = symbol_;
    }
}

/// 根父币最小模拟：只提供符号读取所需的 symbol()
contract RootTokenMock {
    string public symbol;

    constructor(string memory symbol_) {
        symbol = symbol_;
    }
}

/// 最小 Pair Factory：只提供 Launch 建池所需的两个入口，并记录每次创建以便断言
contract PairFactoryMock {
    mapping(address => mapping(address => address)) private _pairByTokens;
    address[] public createdPairs;

    function getPair(address tokenA, address tokenB) external view returns (address pair) {
        return _pairByTokens[tokenA][tokenB];
    }

    function createPair(address tokenA, address tokenB) external returns (address pair) {
        require(tokenA != address(0) && tokenB != address(0), "zero token");
        pair = address(uint160(uint256(keccak256(abi.encodePacked(tokenA, tokenB)))));
        _pairByTokens[tokenA][tokenB] = pair;
        _pairByTokens[tokenB][tokenA] = pair;
        createdPairs.push(pair);
    }

    function createdPairCount() external view returns (uint256) {
        return createdPairs.length;
    }
}

contract ZeroReturningPairFactory {
    function getPair(address, address) external pure returns (address) {
        return address(0);
    }

    function createPair(address, address) external pure returns (address) {
        return address(0);
    }
}

/// 首币的 Pair 正常返回、其后一律返回零，用于覆盖子币建池失败分支
contract ZeroReturningAfterFirstPairFactory {
    address private _firstPair;

    function getPair(address, address) external pure returns (address) {
        return address(0);
    }

    function createPair(address, address) external returns (address) {
        if (_firstPair != address(0)) return address(0);
        _firstPair = address(0xF1);
        return _firstPair;
    }
}

/// 持有一个成员身份、在 onTokenLaunched 里用另一个符号重入 launchToken 的分发方
contract ReenteringDistributor is ILaunchDistributor {
    Launch public launch;
    address public parentToken;
    uint256 public memberId;
    string public reentrySymbol;
    bool public reentered;

    function configure(Launch launch_, address parentToken_, uint256 memberId_, string memory reentrySymbol_) external {
        launch = launch_;
        parentToken = parentToken_;
        memberId = memberId_;
        reentrySymbol = reentrySymbol_;
    }

    function launchToken(string calldata symbol, DistributorMode mode) external returns (address) {
        return launch.launchToken(symbol, parentToken, memberId, address(this), mode, "");
    }

    function onTokenLaunched(address, address, uint256, bytes calldata) external {
        if (reentered) return;
        reentered = true;
        launch.launchToken(reentrySymbol, parentToken, memberId, address(this), DistributorMode.NoCallback, "");
    }
}

contract LaunchTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant BASE_DIVISOR = 1e8;
    uint256 private constant BYTES_THRESHOLD = 7;
    uint256 private constant MULTIPLIER = 10;
    uint256 private constant MAX_NAME_LENGTH = 32;

    uint256 private constant LAUNCH_COUNT_THRESHOLD_RATIO = 1e16;
    uint256 private constant MAX_LAUNCH_COUNT = 100;
    uint256 private constant SYMBOL_LENGTH = 3;
    uint256 private constant LAUNCH_AMOUNT = 100 ether;
    uint256 private constant MAX_SUPPLY = 200 ether;
    uint256 private constant CALLER_FUNDING = 10 ether;

    address private ROOT;
    address private constant SUB_DISTRIBUTOR = address(0x9ABC);
    address private constant EOA = address(0xBEEF);

    Launch private launch;
    MemberNFT private member;
    LOVE20Token private firstToken;
    MintAccount private mintAccount;
    Caller private alice;
    Caller private bob;
    Caller private carol;
    CallbackDistributor private distributor;
    PairFactoryMock private pairFactory;

    uint256 private aliceMemberId;
    uint256 private bobMemberId;
    uint256 private carolMemberId;

    function setUp() public {
        ROOT = address(this);
        mintAccount = new MintAccount();
        alice = new Caller();
        bob = new Caller();
        carol = new Caller();
        distributor = new CallbackDistributor();
        pairFactory = new PairFactoryMock();

        (launch, member) = _launchWithMember(_validParams());
        firstToken = LOVE20Token(launch.FIRST_TOKEN_ADDRESS());

        _fundAndApprove(alice, firstToken, member);
        _fundAndApprove(bob, firstToken, member);
        _fundAndApprove(carol, firstToken, member);

        (aliceMemberId, ) = alice.mintMember(member, "alice");
        (bobMemberId, ) = bob.mintMember(member, "bob");
        (carolMemberId, ) = carol.mintMember(member, "carol");
    }

    // ============ constructor ============

    function testConstructorCreatesFirstTokenAndWiresDependencies() public view {
        require(launch.MINT_ADDRESS() == address(mintAccount), "mint");
        require(launch.MEMBER_NFT_ADDRESS() == address(member), "member");
        require(launch.ROOT_PARENT_TOKEN_ADDRESS() == ROOT, "root parent");
        require(launch.FIRST_TOKEN_ADDRESS() == address(firstToken), "first token getter");
        require(launch.TOKEN_SYMBOL_LENGTH() == SYMBOL_LENGTH, "symbol length");
        require(
            launch.LAUNCH_COUNT_THRESHOLD_RATIO() == LAUNCH_COUNT_THRESHOLD_RATIO,
            "launch count threshold ratio"
        );
        require(launch.MAX_LAUNCH_COUNT() == MAX_LAUNCH_COUNT, "max launch count");
        require(launch.LAUNCH_AMOUNT() == LAUNCH_AMOUNT, "launch amount");
        require(launch.MAX_SUPPLY() == MAX_SUPPLY, "max supply");

        // MemberNFT 只保存首币地址
        require(member.LOVE20_TOKEN_ADDRESS() == address(firstToken), "member fee token");

        // 登记账本：首币已登记且父币为根父币
        require(launch.isLOVE20Token(address(firstToken)), "first token registered");
        require(launch.parentToken(address(firstToken)) == ROOT, "first token parent");
        require(launch.distributorByTokenAddress(address(firstToken)) == address(this), "first token distributor");
        require(launch.tokenAddressBySymbol("LOVE") == address(firstToken), "first token symbol ledger");
        (address[] memory list, uint256 total) = launch.tokens(0, 10, false);
        require(total == 1 && list.length == 1 && list[0] == address(firstToken), "tokens list");
        (list, total) = launch.childTokens(ROOT, 0, 10, false);
        require(total == 1 && list.length == 1 && list[0] == address(firstToken), "child tokens");
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 0, "no launch count");

        // 首币本体
        require(keccak256(bytes(firstToken.name())) == keccak256("LOVE20"), "token name");
        require(keccak256(bytes(firstToken.symbol())) == keccak256("LOVE"), "token symbol");
        require(firstToken.balanceOf(address(this)) == LAUNCH_AMOUNT - 3 * CALLER_FUNDING, "distributor balance");
        require(firstToken.totalSupply() == LAUNCH_AMOUNT - member.totalBurnedForMint(), "supply conservation");
        require(firstToken.MAX_SUPPLY() == MAX_SUPPLY, "token max supply");
        require(firstToken.MINTER() == address(mintAccount), "token minter");
        require(firstToken.PARENT_TOKEN_ADDRESS() == ROOT, "token parent");

        // 首币的 Pair 在同一个构造交易内创建
        require(launch.PAIR_FACTORY_ADDRESS() == address(pairFactory), "pair factory");
        require(pairFactory.createdPairCount() == 1, "first token pair created");
        require(pairFactory.getPair(address(firstToken), ROOT) == pairFactory.createdPairs(0), "first token pair wired");
    }

    function testConstructorEmitsGenesisTokenCreatedForFirstToken() public {
        LaunchInitParams memory params = _freshParams();

        vm.recordLogs();
        Launch freshLaunch = new Launch(params);

        address firstTokenAddress = freshLaunch.FIRST_TOKEN_ADDRESS();
        bool found;
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 eventSelector = keccak256("GenesisTokenCreated(address,address,address,string,string)");
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(freshLaunch) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != eventSelector) continue;
            require(logs[i].topics.length == 3, "two indexed arguments");
            require(logs[i].topics[1] == bytes32(uint256(uint160(firstTokenAddress))), "event token");
            require(logs[i].topics[2] == bytes32(uint256(uint160(ROOT))), "event parent");
            (address distributorAddress, string memory name, string memory symbol) =
                abi.decode(logs[i].data, (address, string, string));
            require(distributorAddress == address(this), "event distributor");
            require(keccak256(bytes(name)) == keccak256("LOVE20"), "event name");
            require(keccak256(bytes(symbol)) == keccak256("LOVE"), "event symbol");
            found = true;
        }
        require(found, "missing GenesisTokenCreated");
        // E1：首币创建 → 登记，创建事件是构造函数的最后一条日志
        require(
            logs[logs.length - 1].emitter == address(freshLaunch)
                && logs[logs.length - 1].topics[0] == eventSelector,
            "GenesisTokenCreated must be the last log of the constructor"
        );
        require(
            _countLogs(logs, address(freshLaunch), keccak256("TokenLaunched(address,address,uint256,address,uint8,string,string)")) == 0,
            "constructor must not emit TokenLaunched"
        );
    }

    function testConstructorRejectsOversizedMetadata() public {
        LaunchInitParams memory params = _freshParams();
        params.name = _repeat("N", 97);
        params.symbol = "LOVE";
        _requireConstructorRevert(
            params, abi.encodeWithSelector(ILaunchErrors.TokenNameTooLong.selector, 97, 96)
        );

        params = _freshParams();
        params.name = "LOVE20";
        params.symbol = _repeat("S", 33);
        _requireConstructorRevert(
            params, abi.encodeWithSelector(ILaunchErrors.TokenSymbolTooLong.selector, 33, 32)
        );
    }

    function testConstructorAcceptsMaxMetadata() public {
        LaunchInitParams memory params = _freshParams();
        params.name = _repeat("N", 96);
        params.symbol = _repeat("S", 32);

        (Launch freshLaunch,) = _launchWithMember(params);

        address firstTokenAddress = freshLaunch.FIRST_TOKEN_ADDRESS();
        require(
            keccak256(bytes(LOVE20Token(firstTokenAddress).name())) == keccak256(bytes(params.name)),
            "max name accepted"
        );
        require(
            keccak256(bytes(LOVE20Token(firstTokenAddress).symbol())) == keccak256(bytes(params.symbol)),
            "max symbol accepted"
        );
    }

    function _repeat(bytes1 char, uint256 count) private pure returns (string memory result) {
        bytes memory out = new bytes(count);
        for (uint256 i; i < count; ++i) {
            out[i] = char;
        }
        result = string(out);
    }

    function testConstructorRevertsWhenPairCreationReturnsZero() public {
        LaunchInitParams memory params = _freshParams();
        params.pairFactoryAddress = address(new ZeroReturningPairFactory());

        _requireConstructorRevert(
            params, abi.encodeWithSelector(ILaunchErrors.PairCreationFailed.selector, ROOT)
        );
    }

    function testConstructorAcceptsEqualSupplySettings() public {
        // launchAmount 与 maxSupply 相等是合法配置
        (Launch equalLaunch,) = _launchWithMember(_params(address(0), MAX_SUPPLY, MAX_SUPPLY, "LOVE"));
        LOVE20Token equalToken = LOVE20Token(equalLaunch.FIRST_TOKEN_ADDRESS());
        require(equalToken.totalSupply() == MAX_SUPPLY, "equal supply");
        require(equalToken.MAX_SUPPLY() == MAX_SUPPLY, "equal max supply");
    }

    function testConstructorRejectsEmptyFirstTokenNameOrSymbol() public {
        LaunchInitParams memory params = _freshParams();
        params.name = "";
        _requireConstructorRevert(params, abi.encodeWithSelector(ILaunchErrors.TokenNameEmpty.selector));

        params = _freshParams();
        params.symbol = "";
        _requireConstructorRevert(params, abi.encodeWithSelector(ILaunchErrors.TokenSymbolEmpty.selector));
    }

    function testConstructorNeverCallsDistributor() public {
        // 首币固定 NoCallback：即使 distributor 是会在回调里回滚的合约，构造也必须成功
        distributor.setRejectNextCall(true);

        LaunchInitParams memory params = _freshParams();
        params.distributor = address(distributor);
        (Launch freshLaunch,) = _launchWithMember(params);

        require(distributor.callCount() == 0, "no callback for the first token");
        LOVE20Token first = LOVE20Token(freshLaunch.FIRST_TOKEN_ADDRESS());
        require(first.balanceOf(address(distributor)) == LAUNCH_AMOUNT, "supply delivered");
        require(freshLaunch.isLOVE20Token(address(first)), "first token registered");
    }

    // ============ 代币登记与查询 ============

    function testRegistrationIsClosedToUnrelatedAddresses() public {
        // 有同名 getter 的无关合约同样返回 false，且不发起外部调用
        FakeToken fake = new FakeToken(ROOT, "LOVE");
        require(!launch.isLOVE20Token(address(fake)), "fake token");
        require(launch.parentToken(address(fake)) == address(0), "fake parent ledger");
        require(launch.distributorByTokenAddress(address(fake)) == address(0), "fake distributor ledger");
        require(!launch.isLOVE20Token(EOA), "eoa");
        require(!launch.isLOVE20Token(address(0)), "zero address");
        require(!launch.isLOVE20Token(address(member)), "unrelated contract");
        require(!launch.isLOVE20Token(address(launch)), "launch itself");
    }

    function testUnregisteredQueriesReturnZeroWithoutReverting() public {
        FakeToken fake = new FakeToken(ROOT, "LOVE");
        require(launch.remainingLaunchCount(address(fake), 1) == 0, "launch count");
        require(launch.issuedLaunchCount(address(fake)) == 0, "issued count");
        require(launch.remainingLaunchCount(address(firstToken), 999) == 0, "unknown member");
        require(launch.tokenAddressBySymbol("ZZZ") == address(0), "unknown symbol");
        require(launch.parentToken(address(0)) == address(0), "zero parent");
        require(launch.distributorByTokenAddress(address(0)) == address(0), "zero distributor");
        require(launch.distributorByTokenAddress(EOA) == address(0), "unknown token distributor");
        (address[] memory list, uint256 total) = launch.childTokens(EOA, 0, 10, false);
        require(total == 0 && list.length == 0, "unknown parent children");
    }

    function testFirstTokenSymbolIsNotAValidSubTokenSymbol() public {
        // 首币符号长度为 4、子币长度配置为 3：首币本身不受该配置约束（见 init 用例的 symbol 断言），
        // 但首币的符号不能反过来当作合法的子币符号发射
        require(bytes(firstToken.symbol()).length == 4, "fixture length");
        require(SYMBOL_LENGTH == 3, "fixture configuration");

        _grantCount(address(firstToken), aliceMemberId, 1);
        (bool ok, bytes memory data) = _launch(alice, "LOVE", address(firstToken), aliceMemberId);
        require(!ok, "first token symbol is not a valid sub-token symbol");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.InvalidTokenSymbolLength.selector, 4, SYMBOL_LENGTH), "symbol length rule"
        );
    }

    // ============ launchToken ============

    function testLaunchTokenReusesPrebuiltPair() public {
        _grantCount(address(firstToken), aliceMemberId, 1);

        address predicted = vm.computeCreateAddress(address(launch), vm.getNonce(address(launch)));
        address prebuiltPair = pairFactory.createPair(predicted, address(firstToken));
        uint256 pairsBefore = pairFactory.createdPairCount();

        address tokenAddress = _launchOk(alice, "AAA", address(firstToken), aliceMemberId);

        require(tokenAddress == predicted, "predicted address");
        require(pairFactory.createdPairCount() == pairsBefore, "no second pair");
        require(pairFactory.getPair(tokenAddress, address(firstToken)) == prebuiltPair, "prebuilt pair reused");
        require(launch.isLOVE20Token(tokenAddress), "registered");
    }

    function testLaunchTokenRevertsWhenPairCreationReturnsZero() public {
        LaunchInitParams memory params = _freshParams();
        params.memberNFTAddress = address(member);
        params.pairFactoryAddress = address(new ZeroReturningAfterFirstPairFactory());
        Launch target = new Launch(params);
        address parentTokenAddress = target.FIRST_TOKEN_ADDRESS();

        mintAccount.addLaunchCount(target, parentTokenAddress, aliceMemberId, 1);

        (, bytes memory data) = _launchAt(target, alice, "AAA", parentTokenAddress, aliceMemberId);
        require(
            keccak256(data)
                == keccak256(abi.encodeWithSelector(ILaunchErrors.PairCreationFailed.selector, parentTokenAddress)),
            "pair creation failure"
        );
    }

    function testDistributorCallbackReentersAndConsumesSecondCount() public {
        ReenteringDistributor reentering = new ReenteringDistributor();
        (uint256 reenteringMemberId,) = alice.mintMember(member, "reenter");
        alice.transferMember(member, address(reentering), reenteringMemberId);
        reentering.configure(launch, address(firstToken), reenteringMemberId, "BBB");
        mintAccount.addLaunchCount(launch, address(firstToken), reenteringMemberId, 2);

        require(reentering.launchToken("AAA", DistributorMode.Callback) != address(0), "outer launch");
        require(reentering.reentered(), "callback ran");
        require(
            launch.remainingLaunchCount(address(firstToken), reenteringMemberId) == 0, "both counts consumed"
        );
        require(launch.tokenAddressBySymbol("AAA") != address(0), "outer symbol registered");
        require(launch.tokenAddressBySymbol("BBB") != address(0), "inner symbol registered");

        (, uint256 total) = launch.tokens(0, 10, false);
        require(total == 3, "two launches appended");
    }

    function testLaunchTokenCreatesRegistersAndConsumesCount() public {
        _grantCount(address(firstToken), aliceMemberId, 2);
        uint256 issuedBefore = launch.issuedLaunchCount(address(firstToken));

        address tokenAddress = _launchOk(alice, "AAA", address(firstToken), aliceMemberId);
        LOVE20Token subToken = LOVE20Token(tokenAddress);

        require(keccak256(bytes(subToken.name())) == keccak256("AAA@LOVE"), "name");
        require(keccak256(bytes(subToken.symbol())) == keccak256("AAA"), "symbol");
        require(subToken.totalSupply() == LAUNCH_AMOUNT, "supply");
        require(subToken.balanceOf(SUB_DISTRIBUTOR) == LAUNCH_AMOUNT, "distributed to distributor");
        require(subToken.MAX_SUPPLY() == MAX_SUPPLY, "max supply");
        require(subToken.MINTER() == address(mintAccount), "minter");
        require(subToken.PARENT_TOKEN_ADDRESS() == address(firstToken), "token parent");

        require(launch.isLOVE20Token(tokenAddress), "registered");
        require(launch.parentToken(tokenAddress) == address(firstToken), "parent ledger");
        require(launch.distributorByTokenAddress(tokenAddress) == SUB_DISTRIBUTOR, "distributor ledger");
        require(launch.tokenAddressBySymbol("AAA") == tokenAddress, "symbol ledger");
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 1, "count consumed");
        require(launch.remainingLaunchCount(address(firstToken), bobMemberId) == 0, "other member untouched");
        require(launch.issuedLaunchCount(address(firstToken)) == issuedBefore, "issued unchanged");

        (address[] memory list, uint256 total) = launch.tokens(0, 10, false);
        require(total == 2 && list[1] == tokenAddress, "appended to token list");
        (list, total) = launch.childTokens(address(firstToken), 0, 10, false);
        require(total == 1 && list[0] == tokenAddress, "child list");

        // 子币的 Pair 也在同一笔发射内创建
        require(pairFactory.createdPairCount() == 2, "sub-token pair created");
        require(
            pairFactory.getPair(tokenAddress, address(firstToken)) == pairFactory.createdPairs(1),
            "sub-token pair wired"
        );
    }

    function testLaunchTokenEmitsTokenLaunched() public {
        // A launcher id above 1 keeps `memberId` distinguishable from the consumed `count`.
        _grantCount(address(firstToken), bobMemberId, 1);

        vm.recordLogs();
        address tokenAddress = _launchOk(bob, "AAA", address(firstToken), bobMemberId);

        bool found;
        bool consumed;
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 eventSelector = keccak256("TokenLaunched(address,address,uint256,address,uint8,string,string)");
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(launch) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] == keccak256("LaunchCountConsumed(address,uint256,uint256)")) {
                require(logs[i].topics[1] == bytes32(uint256(uint160(address(firstToken)))), "consumed ledger");
                require(logs[i].topics[2] == bytes32(bobMemberId), "consumed member");
                uint256 remaining = abi.decode(logs[i].data, (uint256));
                require(remaining == 0, "consumed payload");
                consumed = true;
                continue;
            }
            if (logs[i].topics[0] != eventSelector) continue;
            require(logs[i].topics.length == 4, "three indexed arguments");
            require(logs[i].topics[1] == bytes32(uint256(uint160(tokenAddress))), "event token");
            require(logs[i].topics[2] == bytes32(uint256(uint160(address(firstToken)))), "event parent");
            require(logs[i].topics[3] == bytes32(bobMemberId), "event launcher member");
            (address distributorAddress, uint8 distributorMode, string memory name, string memory symbol) =
                abi.decode(logs[i].data, (address, uint8, string, string));
            require(distributorAddress == SUB_DISTRIBUTOR, "event distributor");
            require(distributorMode == uint8(DistributorMode.NoCallback), "event distributor mode");
            require(keccak256(bytes(name)) == keccak256("AAA@LOVE"), "event name");
            require(keccak256(bytes(symbol)) == keccak256("AAA"), "event symbol");
            found = true;
        }
        require(found, "missing TokenLaunched");
        require(consumed, "missing LaunchCountConsumed");
        // 反向断言：只发一条 TokenLaunched，且不产生其它 Launch 事件
        require(_countLogs(logs, address(launch), eventSelector) == 1, "exactly one TokenLaunched");
        require(
            _countLogs(logs, address(launch), keccak256("LaunchCountConsumed(address,uint256,uint256)")) == 1,
            "exactly one LaunchCountConsumed"
        );
        require(_countLogs(logs, address(launch), keccak256("LaunchCountAdded(address,uint256,uint256,uint256,uint256)")) == 0, "no added");
        require(
            _countLogs(logs, address(launch), keccak256("LaunchCountMerged(address,uint256,uint256,uint256,uint256,uint256)")) == 0,
            "no merged"
        );
        require(_countLogs(logs, address(launch), keccak256("TokenCreated(address,address,string,string,address)")) == 0, "no TokenCreated");
    }

    function testLaunchTokenRejectsInvalidSymbols() public {
        string[] memory invalid = new string[](14);
        invalid[0] = "";
        invalid[1] = "AA";
        invalid[2] = "AAAA";
        invalid[3] = "1AA";
        invalid[4] = "aAA";
        invalid[5] = "A1a";
        invalid[6] = "A-A";
        invalid[7] = "A A";
        // 紧邻允许区间的字符：首字符下界 0x40('@')、上界 0x5B('[')；其余字符 0x2F('/')、
        // 0x3A(':')、0x40('@')、0x5B('[')，用来钉住四个边界的放宽变异
        invalid[8] = "@AA";
        invalid[9] = "[AA";
        invalid[10] = "A/A";
        invalid[11] = "A:A";
        invalid[12] = "A@A";
        invalid[13] = "A[A";

        _grantCount(address(firstToken), aliceMemberId, 2);
        for (uint256 i; i < invalid.length; ++i) {
            (bool ok, bytes memory data) = _launch(alice, invalid[i], address(firstToken), aliceMemberId);
            require(!ok, "invalid symbol must revert");
            _expectData(data, _invalidSymbolError(invalid[i], SYMBOL_LENGTH), "symbol selector");
        }
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 2, "no count consumed");

        // 合法符号：首字符 A-Z 或汉字，其余 A-Z、0-9 或汉字；汉字符号的合法与边界见
        // testLaunchTokenAcceptsChineseSymbols 与 testLaunchTokenRejectsInvalidUtf8AndOutOfRangeSymbols
        address firstAddress = _launchOk(alice, "A0Z", address(firstToken), aliceMemberId);
        address secondAddress = _launchOk(alice, "ZZ9", address(firstToken), aliceMemberId);
        require(firstAddress != secondAddress, "distinct tokens");
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 0, "both counts consumed");
    }

    function testLaunchTokenAcceptsChineseSymbols() public {
        _grantCount(address(firstToken), aliceMemberId, 3);

        // "中" 为 U+4E2D；"一" 为 U+4E00，钉住允许区间下界；E9BFBF 为 U+9FFF，钉住上界
        string memory upperBoundSymbol = _symbolFromBytes(abi.encodePacked(hex"E9BFBF"));
        address zhong = _launchOk(alice, unicode"中", address(firstToken), aliceMemberId);
        address lowerBound = _launchOk(alice, unicode"一", address(firstToken), aliceMemberId);
        address upperBound = _launchOk(alice, upperBoundSymbol, address(firstToken), aliceMemberId);

        LOVE20Token zhongToken = LOVE20Token(zhong);
        require(keccak256(bytes(zhongToken.symbol())) == keccak256(bytes(unicode"中")), "chinese symbol");
        require(keccak256(bytes(zhongToken.name())) == keccak256(bytes(unicode"中@LOVE")), "chinese name");
        require(launch.tokenAddressBySymbol(unicode"中") == zhong, "chinese symbol ledger");
        require(launch.tokenAddressBySymbol(unicode"一") == lowerBound, "lower bound code point accepted");
        require(launch.tokenAddressBySymbol(upperBoundSymbol) == upperBound, "upper bound code point accepted");
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 0, "three counts consumed");
    }

    function testLaunchTokenRejectsInvalidUtf8AndOutOfRangeSymbols() public {
        string[] memory invalid = new string[](14);
        // 字节数不匹配：6 字节与 4 字节都不是配置的 3
        invalid[0] = unicode"中文";
        invalid[1] = unicode"中A";
        invalid[2] = unicode"A中";
        // 紧邻允许区间之外：U+4DFF（下界之下）、U+A000（上界之上，彝文）、U+3400（扩展 A）
        invalid[3] = _symbolFromBytes(abi.encodePacked(hex"E4B7BF"));
        invalid[4] = _symbolFromBytes(abi.encodePacked(hex"EA8080"));
        invalid[5] = _symbolFromBytes(abi.encodePacked(hex"E39080"));
        // 全角字符 U+FF21、四字节起始字节、孤立的续字节
        invalid[6] = _symbolFromBytes(abi.encodePacked(hex"EFBCA1"));
        invalid[7] = _symbolFromBytes(abi.encodePacked(hex"F09F98"));
        invalid[8] = _symbolFromBytes(abi.encodePacked(hex"808080"));
        // 不完整或损坏的多字节序列："中" 的第三字节被替换、尾部截断、双字节起始字节
        invalid[9] = _symbolFromBytes(abi.encodePacked(hex"E4B841"));
        invalid[10] = _symbolFromBytes(abi.encodePacked(hex"4142E4"));
        invalid[11] = _symbolFromBytes(abi.encodePacked(hex"C3A941"));
        // 长度正确但尾部脏字节：ASCII 后跟孤立的续字节
        invalid[12] = _symbolFromBytes(abi.encodePacked(hex"418080"));
        invalid[13] = _symbolFromBytes(abi.encodePacked(hex"414280"));

        _grantCount(address(firstToken), aliceMemberId, 1);
        for (uint256 i; i < invalid.length; ++i) {
            (bool ok, bytes memory data) = _launch(alice, invalid[i], address(firstToken), aliceMemberId);
            require(!ok, "invalid symbol must revert");
            _expectData(data, _invalidSymbolError(invalid[i], SYMBOL_LENGTH), "symbol selector");
        }
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 1, "no count consumed");
    }

    function testLaunchTokenAcceptsMixedChineseAndAsciiSymbols() public {
        // 符号长度配置为 6 字节：两个汉字、六个 ASCII、或中英数字混排都合法
        LaunchInitParams memory params = _paramsAtRoot(address(0), ROOT, "LOVE");
        params.tokenSymbolLength = 6;
        (Launch bootedLaunch, MemberNFT bootedMember) = _launchWithMember(params);
        LOVE20Token bootedToken = LOVE20Token(bootedLaunch.FIRST_TOKEN_ADDRESS());
        _fundAndApprove(carol, bootedToken, bootedMember);
        (uint256 memberId, ) = carol.mintMember(bootedMember, "dave");
        _grantCountAt(bootedLaunch, address(bootedToken), memberId, 4);

        address pureChinese = _launchOkAt(bootedLaunch, carol, unicode"中文", address(bootedToken), memberId);
        address pureAscii = _launchOkAt(bootedLaunch, carol, "ABCDEF", address(bootedToken), memberId);
        address mixedLetters = _launchOkAt(bootedLaunch, carol, unicode"中AAB", address(bootedToken), memberId);
        address mixedDigit = _launchOkAt(bootedLaunch, carol, unicode"中1AB", address(bootedToken), memberId);

        require(bootedLaunch.tokenAddressBySymbol(unicode"中文") == pureChinese, "two chinese characters");
        require(bootedLaunch.tokenAddressBySymbol("ABCDEF") == pureAscii, "six ascii characters");
        require(bootedLaunch.tokenAddressBySymbol(unicode"中AAB") == mixedLetters, "chinese first mixed");
        require(bootedLaunch.tokenAddressBySymbol(unicode"中1AB") == mixedDigit, "digit after chinese");

        // 字节数不匹配与数字开头仍回滚
        (bool ok, bytes memory data) = _launchAt(bootedLaunch, carol, unicode"中", address(bootedToken), memberId);
        require(!ok, "three bytes is not six");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.InvalidTokenSymbolLength.selector, 3, 6), "length selector"
        );
        (ok, data) = _launchAt(bootedLaunch, carol, "1AAAAA", address(bootedToken), memberId);
        require(!ok, "digit first character must revert");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.InvalidTokenSymbolCharacters.selector), "first character selector"
        );
        require(bootedLaunch.remainingLaunchCount(address(bootedToken), memberId) == 0, "four counts consumed");
    }

    /// 校验器的码点分界：U+4E00-U+9FFF 接受，区间之外回滚；fuzz 在分界附近扫过
    function testFuzzLaunchTokenChineseSymbolCodePointBoundary(uint24 seed) public {
        uint32 codePoint = 0x4D00 + (uint32(seed) % 0x5400);
        string memory symbol = _symbolFromBytes(
            abi.encodePacked(
                bytes1(uint8(0xE0 | (codePoint >> 12))),
                bytes1(uint8(0x80 | ((codePoint >> 6) & 0x3F))),
                bytes1(uint8(0x80 | (codePoint & 0x3F)))
            )
        );
        bool expected = codePoint >= 0x4E00 && codePoint <= 0x9FFF;

        _grantCount(address(firstToken), aliceMemberId, 1);
        (bool ok, bytes memory data) = _launch(alice, symbol, address(firstToken), aliceMemberId);
        if (expected) {
            require(ok, "code point in range must be accepted");
            require(launch.tokenAddressBySymbol(symbol) == abi.decode(data, (address)), "registered");
        } else {
            require(!ok, "code point out of range must revert");
            _expectData(data, _invalidSymbolError(symbol, SYMBOL_LENGTH), "symbol selector");
        }
    }

    function testLaunchTokenRejectsZeroDistributor() public {
        _grantCount(address(firstToken), aliceMemberId, 1);
        (bool ok, bytes memory data) = alice.forward(
            address(launch),
            _launchCalldata(
                "AAA",
                address(firstToken),
                aliceMemberId,
                address(0),
                DistributorMode.NoCallback,
                _emptyData()
            )
        );
        require(!ok, "zero distributor must revert");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.ZeroDistributorAddress.selector), "distributor selector"
        );
    }

    function testLaunchTokenEnforcesDataAndModeRules() public {
        _grantCount(address(firstToken), aliceMemberId, 1);

        bytes memory oneValue = hex"aabb";

        (bool ok, bytes memory data) = alice.forward(
            address(launch),
            _launchCalldata(
                "AAA",
                address(firstToken),
                aliceMemberId,
                address(distributor),
                DistributorMode.NoCallback,
                oneValue
            )
        );
        require(ok, "no callback ignores data");
        address tokenAddress = abi.decode(data, (address));
        require(tokenAddress != address(0), "token created");
        require(distributor.callCount() == 0, "no callback invoked");

        // Callback 要求 distributor 是合约
        (ok, data) = alice.forward(
            address(launch),
            _launchCalldata(
                "AAA",
                address(firstToken),
                aliceMemberId,
                EOA,
                DistributorMode.Callback,
                _emptyData()
            )
        );
        require(!ok, "eoa callback must revert");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.DistributorNotContract.selector, EOA), "mode selector"
        );

        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 0, "count consumed");
    }

    function testLaunchTokenInvokesCallbackDistributor() public {
        _grantCount(address(firstToken), aliceMemberId, 1);

        bytes memory data = hex"aabbcc";

        (bool ok, bytes memory returnData) = alice.forward(
            address(launch),
            _launchCalldata(
                "AAA", address(firstToken), aliceMemberId, address(distributor), DistributorMode.Callback, data
            )
        );
        require(ok, "callback launch");
        address tokenAddress = abi.decode(returnData, (address));

        require(distributor.callCount() == 1, "called once");
        require(distributor.lastTokenAddress() == tokenAddress, "callback token");
        require(distributor.lastParentTokenAddress() == address(firstToken), "callback parent");
        require(distributor.lastLauncherMemberId() == aliceMemberId, "callback member");
        require(keccak256(distributor.lastData()) == keccak256(data), "payload forwarded verbatim");
        require(LOVE20Token(tokenAddress).balanceOf(address(distributor)) == LAUNCH_AMOUNT, "supply to distributor");
        require(launch.isLOVE20Token(tokenAddress), "registered before callback");
    }

    function testLaunchTokenNoCallbackSkipsContractCallback() public {
        _grantCount(address(firstToken), aliceMemberId, 1);

        (bool ok, bytes memory data) = alice.forward(
            address(launch),
            _launchCalldata(
                "AAA",
                address(firstToken),
                aliceMemberId,
                address(distributor),
                DistributorMode.NoCallback,
                _emptyData()
            )
        );
        require(ok, "no callback launch");
        address tokenAddress = abi.decode(data, (address));
        require(distributor.callCount() == 0, "callback skipped");
        require(LOVE20Token(tokenAddress).balanceOf(address(distributor)) == LAUNCH_AMOUNT, "supply delivered");
    }

    function testLaunchTokenCallbackObservesCompletedRegistration() public {
        _grantCount(address(firstToken), aliceMemberId, 2);
        distributor.setProbe(launch);

        (bool ok, bytes memory data) = alice.forward(
            address(launch),
            _launchCalldata(
                "AAA",
                address(firstToken),
                aliceMemberId,
                address(distributor),
                DistributorMode.Callback,
                _emptyData()
            )
        );
        require(ok, "callback launch");
        address tokenAddress = abi.decode(data, (address));

        // 回调时：代币已创建并收到首批供应、已登记、次数已扣减
        require(distributor.observedBalance() == LAUNCH_AMOUNT, "supply delivered before callback");
        require(distributor.observedRegistered(), "registration before callback");
        require(distributor.observedLaunchCount() == 1, "count consumed before callback");
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 1, "count after launch");
        require(launch.isLOVE20Token(tokenAddress), "token stays registered");
    }

    function testLaunchTokenCallbackFailureRollsBack() public {
        _grantCount(address(firstToken), aliceMemberId, 1);
        distributor.setRejectNextCall(true);

        (bool ok, bytes memory data) = alice.forward(
            address(launch),
            _launchCalldata(
                "AAA",
                address(firstToken),
                aliceMemberId,
                address(distributor),
                DistributorMode.Callback,
                _emptyData()
            )
        );
        require(!ok, "callback failure must revert");
        _expectData(data, abi.encodeWithSelector(DistributorCallbackFailed.selector), "callback error bubbles up");

        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 1, "count restored");
        require(launch.tokenAddressBySymbol("AAA") == address(0), "symbol not registered");
        (address[] memory list, uint256 total) = launch.tokens(0, 10, false);
        require(total == 1 && list.length == 1, "no token appended");
        require(launch.issuedLaunchCount(address(firstToken)) == 1, "issued unchanged");
    }

    function testLaunchTokenRejectsUnregisteredParent() public {
        _grantCount(address(firstToken), aliceMemberId, 1);
        FakeToken fake = new FakeToken(ROOT, "FAKE");

        address[4] memory parents = [address(0), EOA, address(fake), address(member)];
        for (uint256 i; i < parents.length; ++i) {
            (bool ok, bytes memory data) = _launch(alice, "AAA", parents[i], aliceMemberId);
            require(!ok, "unregistered parent must revert");
            _expectData(
                data,
                abi.encodeWithSelector(ILaunchErrors.ParentTokenNotRegistered.selector, parents[i]),
                "parent selector"
            );
        }
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 1, "count untouched");
    }

    function testLaunchTokenRejectsMissingMember() public {
        // 即使次数账本有余量，不存在的 memberId 也必须先由 MemberNFT 的标准错误回滚
        _grantCount(address(firstToken), 999, 1);
        _grantCount(address(firstToken), 0, 1);

        (bool ok, bytes memory data) = _launch(alice, "AAA", address(firstToken), 999);
        require(!ok, "missing member must revert");
        _expectData(data, abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999), "member nft error");

        (ok, data) = _launch(alice, "AAA", address(firstToken), 0);
        require(!ok, "zero member must revert");
        _expectData(
            data, abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0), "zero member nft error"
        );

        require(launch.remainingLaunchCount(address(firstToken), 999) == 1, "count untouched");
    }

    function testLaunchTokenRejectsNonOwner() public {
        _grantCount(address(firstToken), aliceMemberId, 1);

        (bool ok, bytes memory data) = _launch(bob, "AAA", address(firstToken), aliceMemberId);
        require(!ok, "non owner must revert");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.NotMemberOwner.selector, aliceMemberId), "owner selector"
        );
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 1, "count untouched");
    }

    function testLaunchTokenRequiresAvailableCount() public {
        (bool ok, bytes memory data) = _launch(alice, "AAA", address(firstToken), aliceMemberId);
        require(!ok, "empty ledger must revert");
        _expectData(
            data,
            abi.encodeWithSelector(ILaunchErrors.InsufficientLaunchCount.selector, aliceMemberId, 1, 0),
            "count selector"
        );

        _grantCount(address(firstToken), aliceMemberId, 1);
        _launchOk(alice, "AAA", address(firstToken), aliceMemberId);

        (ok, data) = _launch(alice, "BBB", address(firstToken), aliceMemberId);
        require(!ok, "consumed count must revert");
        _expectData(
            data,
            abi.encodeWithSelector(ILaunchErrors.InsufficientLaunchCount.selector, aliceMemberId, 1, 0),
            "consumed selector"
        );
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 0, "ledger drained");
        require(launch.tokenAddressBySymbol("BBB") == address(0), "nothing created");
    }

    function testLaunchTokenChecksOwnershipThenParametersThenExistenceThenLedger() public {
        // 鉴权优先：不持有成员时，先于任何参数校验报错
        (bool ok, bytes memory data) = _launch(bob, "aa", address(0), aliceMemberId);
        require(
            !ok
                && keccak256(data)
                    == keccak256(abi.encodeWithSelector(ILaunchErrors.NotMemberOwner.selector, aliceMemberId)),
            "ownership before parameters"
        );

        // 参数优先：符号非法 + distributor 为零
        (ok, data) = alice.forward(
            address(launch),
            _launchCalldata(
                "aa", address(firstToken), aliceMemberId, address(0), DistributorMode.NoCallback, _emptyData()
            )
        );
        require(
            !ok
                && keccak256(data)
                    == keccak256(abi.encodeWithSelector(ILaunchErrors.InvalidTokenSymbolLength.selector, 2, SYMBOL_LENGTH)),
            "symbol before distributor"
        );

        // 参数优先：distributor 为零 + 父币未登记
        (ok, data) = alice.forward(
            address(launch),
            _launchCalldata(
                "AAA", address(0), aliceMemberId, address(0), DistributorMode.NoCallback, _emptyData()
            )
        );
        require(
            !ok
                && keccak256(data)
                    == keccak256(abi.encodeWithSelector(ILaunchErrors.ZeroDistributorAddress.selector)),
            "distributor before parent"
        );

        // 参数优先于存在性：父币未登记
        (ok, data) = _launch(alice, "AAA", address(0), aliceMemberId);
        require(
            !ok
                && keccak256(data)
                    == keccak256(abi.encodeWithSelector(ILaunchErrors.ParentTokenNotRegistered.selector, address(0))),
            "parent before ledger"
        );

        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 0, "no state change");
        require(launch.tokenAddressBySymbol("AAA") == address(0), "no token created");
    }

    function testLaunchCountFollowsMemberTransfer() public {
        _grantCount(address(firstToken), aliceMemberId, 1);
        alice.transferMember(member, address(bob), aliceMemberId);
        require(member.ownerOf(aliceMemberId) == address(bob), "transferred");

        (bool ok, bytes memory data) = _launch(alice, "AAA", address(firstToken), aliceMemberId);
        require(!ok, "former owner must revert");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.NotMemberOwner.selector, aliceMemberId), "owner selector"
        );

        _launchOk(bob, "AAA", address(firstToken), aliceMemberId);
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 0, "count follows the member id");
    }

    function testLaunchTokenRejectsDuplicateSymbol() public {
        _grantCount(address(firstToken), aliceMemberId, 2);
        _launchOk(alice, "AAA", address(firstToken), aliceMemberId);
        address secondParent = _launchOk(alice, "BBB", address(firstToken), aliceMemberId);

        // 符号全局唯一：换父币也撞
        _grantCount(secondParent, aliceMemberId, 1);
        (bool ok, bytes memory data) = _launch(alice, "AAA", secondParent, aliceMemberId);
        require(!ok, "duplicate symbol must revert");
        _expectData(
            data,
            abi.encodeWithSelector(ILaunchErrors.TokenSymbolAlreadyExists.selector, keccak256(bytes("AAA"))),
            "duplicate selector"
        );
        require(launch.remainingLaunchCount(secondParent, aliceMemberId) == 1, "count untouched");

        // 首币符号占位同一账本：首币符号长度为 3 的部署下无法再发射同名子币
        (Launch booted, LOVE20Token bootedToken, , uint256 memberId) = _bootSystem("LOV", carol, "dave");
        _grantCountAt(booted, address(bootedToken), memberId, 1);
        (ok, data) = _launchAt(booted, carol, "LOV", address(bootedToken), memberId);
        require(!ok, "first token symbol occupies the ledger");
        _expectData(
            data,
            abi.encodeWithSelector(ILaunchErrors.TokenSymbolAlreadyExists.selector, keccak256(bytes("LOV"))),
            "first token symbol selector"
        );
    }

    function testLaunchTokenAppliesTestPrefixAndChecksFinalSymbol() public {
        (Launch booted, LOVE20Token bootedToken, , uint256 memberId) = _bootSystem("TestLOVE", carol, "dave");
        require(keccak256(bytes(bootedToken.symbol())) == keccak256("TestLOVE"), "first token symbol untouched");
        require(booted.tokenAddressBySymbol("TestLOVE") == address(bootedToken), "first token ledger");

        _grantCountAt(booted, address(bootedToken), memberId, 2);
        address prefixed = _launchOkAt(booted, carol, "AAA", address(bootedToken), memberId);
        LOVE20Token prefixedToken = LOVE20Token(prefixed);

        // 前缀施加在校验之后，最终符号与名称都带前缀
        require(keccak256(bytes(prefixedToken.symbol())) == keccak256("TestAAA"), "prefixed symbol");
        require(keccak256(bytes(prefixedToken.name())) == keccak256("TestAAA@TestLOVE"), "prefixed name");
        require(booted.tokenAddressBySymbol("TestAAA") == prefixed, "final symbol ledger");
        require(booted.tokenAddressBySymbol("AAA") == address(0), "unprefixed symbol not registered");

        // 唯一性按最终符号判定
        (bool ok, bytes memory data) = _launchAt(booted, carol, "AAA", address(bootedToken), memberId);
        require(!ok, "duplicate final symbol must revert");
        _expectData(
            data,
            abi.encodeWithSelector(ILaunchErrors.TokenSymbolAlreadyExists.selector, keccak256(bytes("TestAAA"))),
            "final symbol selector"
        );
    }

    // ============ mergeLaunchCount ============

    function testMergeLaunchCountMovesCountAndEmits() public {
        _grantCount(address(firstToken), aliceMemberId, 5);
        _grantCount(address(firstToken), bobMemberId, 1);

        vm.recordLogs();
        (bool ok, ) = _merge(alice, address(firstToken), aliceMemberId, bobMemberId, 3);
        require(ok, "merge");

        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 2, "source decreased");
        require(launch.remainingLaunchCount(address(firstToken), bobMemberId) == 4, "target increased");
        require(launch.issuedLaunchCount(address(firstToken)) == 6, "issued unchanged");

        bool found;
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 eventSelector = keccak256("LaunchCountMerged(address,uint256,uint256,uint256,uint256,uint256)");
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(launch) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != eventSelector) continue;
            require(logs[i].topics[1] == bytes32(uint256(uint160(address(firstToken)))), "event token");
            require(logs[i].topics[2] == bytes32(aliceMemberId), "event source");
            require(logs[i].topics[3] == bytes32(bobMemberId), "event target");
            (uint256 count, uint256 sourceRemaining, uint256 targetRemaining) =
                abi.decode(logs[i].data, (uint256, uint256, uint256));
            require(count == 3, "event count");
            require(sourceRemaining == 2, "event source remaining");
            require(targetRemaining == 4, "event target remaining");
            found = true;
        }
        require(found, "missing LaunchCountMerged");
        // 反向断言：只发一条 LaunchCountMerged，且不产生其它 Launch 事件
        require(_countLogs(logs, address(launch), eventSelector) == 1, "exactly one LaunchCountMerged");
        require(
            _countLogs(logs, address(launch), keccak256("TokenLaunched(address,address,uint256,address,uint8,string,string)")) == 0,
            "no launch event"
        );
        require(_countLogs(logs, address(launch), keccak256("LaunchCountAdded(address,uint256,uint256,uint256,uint256)")) == 0, "no added");

        // 目标不需要由调用者持有：向 carol 的成员融合同样成立
        (ok, ) = _merge(alice, address(firstToken), aliceMemberId, carolMemberId, 2);
        require(ok, "merge to third party");
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 0, "source drained");
        require(launch.remainingLaunchCount(address(firstToken), carolMemberId) == 2, "third party increased");
    }

    function testMergeLaunchCountRejectsSameMemberOrZeroCount() public {
        _grantCount(address(firstToken), aliceMemberId, 5);

        (bool ok, bytes memory data) = _merge(alice, address(firstToken), aliceMemberId, aliceMemberId, 1);
        require(!ok, "same member must revert");
        _expectData(
            data,
            abi.encodeWithSelector(
                ILaunchErrors.SourceEqualsTarget.selector, aliceMemberId
            ),
            "same member selector"
        );

        (ok, data) = _merge(alice, address(firstToken), aliceMemberId, bobMemberId, 0);
        require(!ok, "zero count must revert");
        _expectData(data, abi.encodeWithSelector(ILaunchErrors.ZeroCount.selector), "zero count selector");

        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 5, "ledger untouched");
    }

    function testMergeLaunchCountRejectsUnregisteredToken() public {
        _grantCount(address(firstToken), aliceMemberId, 5);
        FakeToken fake = new FakeToken(ROOT, "FAKE");

        (bool ok, bytes memory data) = _merge(alice, address(fake), aliceMemberId, bobMemberId, 1);
        require(!ok, "unregistered token must revert");
        _expectData(
            data,
            abi.encodeWithSelector(ILaunchErrors.TokenNotRegistered.selector, address(fake)),
            "token selector"
        );

        (ok, data) = _merge(alice, EOA, aliceMemberId, bobMemberId, 1);
        require(!ok, "eoa token must revert");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.TokenNotRegistered.selector, EOA), "eoa token selector"
        );

        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 5, "ledger untouched");
    }

    function testMergeLaunchCountRejectsMissingMembers() public {
        _grantCount(address(firstToken), 999, 5);
        _grantCount(address(firstToken), 0, 5);

        (bool ok, bytes memory data) = _merge(alice, address(firstToken), 999, bobMemberId, 1);
        require(!ok, "missing source must revert");
        _expectData(
            data, abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999), "source member error"
        );

        (ok, data) = _merge(alice, address(firstToken), aliceMemberId, 999, 1);
        require(!ok, "missing target must revert");
        _expectData(
            data, abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999), "target member error"
        );

        // memberId 不从 0 开始，0 永远无效：源与目标两个方向都覆盖
        (ok, data) = _merge(alice, address(firstToken), 0, bobMemberId, 1);
        require(!ok, "zero source must revert");
        _expectData(
            data, abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0), "zero source error"
        );

        (ok, data) = _merge(alice, address(firstToken), aliceMemberId, 0, 1);
        require(!ok, "zero target must revert");
        _expectData(
            data, abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0), "zero target error"
        );
    }

    function testMergeLaunchCountRejectsNonOwner() public {
        _grantCount(address(firstToken), aliceMemberId, 5);

        (bool ok, bytes memory data) = _merge(bob, address(firstToken), aliceMemberId, bobMemberId, 1);
        require(!ok, "non owner must revert");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.NotMemberOwner.selector, aliceMemberId), "owner selector"
        );
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 5, "ledger untouched");
    }

    function testMergeLaunchCountRejectsInsufficientCount() public {
        _grantCount(address(firstToken), aliceMemberId, 2);

        (bool ok, bytes memory data) = _merge(alice, address(firstToken), aliceMemberId, bobMemberId, 3);
        require(!ok, "insufficient count must revert");
        _expectData(
            data,
            abi.encodeWithSelector(ILaunchErrors.InsufficientLaunchCount.selector, aliceMemberId, 3, 2),
            "count selector"
        );
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 2, "source untouched");
        require(launch.remainingLaunchCount(address(firstToken), bobMemberId) == 0, "target untouched");
    }

    function testMergeLaunchCountChecksOwnershipThenParametersThenExistenceThenLedger() public {
        // 鉴权优先：不持有源成员时，先于任何参数校验报错
        (bool ok, bytes memory data) = _merge(bob, EOA, aliceMemberId, bobMemberId, 0);
        require(!ok, "ownership before parameters");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.NotMemberOwner.selector, aliceMemberId), "ownership before parameters"
        );

        // 零值 memberId 与不存在成员同走 ownerOf，鉴权先命中
        (ok, data) = _merge(bob, EOA, 0, 0, 1);
        require(!ok, "zero member");
        _expectData(data, abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 0), "zero member");

        // 参数优先：同成员 + count 为零
        (ok, data) = _merge(alice, address(firstToken), aliceMemberId, aliceMemberId, 0);
        require(!ok, "same before count");
        _expectData(
            data,
            abi.encodeWithSelector(
                ILaunchErrors.SourceEqualsTarget.selector, aliceMemberId
            ),
            "same before count"
        );

        // 参数优先于存在性：count 为零 + 未登记 token
        (ok, data) = _merge(alice, EOA, aliceMemberId, bobMemberId, 0);
        require(!ok, "count before token");
        _expectData(data, abi.encodeWithSelector(ILaunchErrors.ZeroCount.selector), "count before token");

        // 鉴权依赖的成员不存在：先于 token 登记校验报错
        (ok, data) = _merge(bob, EOA, 999, bobMemberId, 1);
        require(!ok, "member before token");
        _expectData(data, abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, 999), "member before token");

        // 持有优先于账本：不持有源 + 源次数不足
        (ok, data) = _merge(bob, address(firstToken), aliceMemberId, bobMemberId, 1);
        require(!ok, "ownership before ledger");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.NotMemberOwner.selector, aliceMemberId), "ownership before ledger"
        );
    }

    // ============ addLaunchCount ============

    function testAddLaunchCountUpdatesTokenLedgerAndEmitsOnce() public {
        // A second holder keeps the ledger total and the member balance apart in the payload.
        mintAccount.addLaunchCount(launch, address(firstToken), bobMemberId, 2);

        vm.recordLogs();
        mintAccount.addLaunchCount(launch, address(firstToken), aliceMemberId, 4);

        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 4, "launch count");
        require(launch.issuedLaunchCount(address(firstToken)) == 6, "issued count");

        // 次数只记入代币自己的维度，根父币维度不再增长
        require(launch.remainingLaunchCount(ROOT, aliceMemberId) == 0, "root count untouched");
        require(launch.issuedLaunchCount(ROOT) == 0, "root issued untouched");

        bool foundFirst;
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 eventSelector = keccak256("LaunchCountAdded(address,uint256,uint256,uint256,uint256)");
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(launch) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != eventSelector) continue;
            (uint256 count, uint256 issuedCount, uint256 memberRemaining) =
                abi.decode(logs[i].data, (uint256, uint256, uint256));
            require(issuedCount != memberRemaining, "ledger total and member balance must be tellable apart");
            require(logs[i].topics[1] == bytes32(uint256(uint160(address(firstToken)))), "event token");
            require(logs[i].topics[2] == bytes32(aliceMemberId), "event member");
            require(count == 4, "event count");
            require(issuedCount == 6, "event issued count");
            require(memberRemaining == 4, "event member remaining");
            foundFirst = true;
        }
        require(foundFirst, "missing LaunchCountAdded");
        // 反向断言：一次成功写入恰好一条 LaunchCountAdded，且不产生其它 Launch 事件
        require(_countLogs(logs, address(launch), eventSelector) == 1, "one LaunchCountAdded");
        require(
            _countLogs(logs, address(launch), keccak256("LaunchCountMerged(address,uint256,uint256,uint256,uint256,uint256)")) == 0,
            "no merged"
        );
        require(
            _countLogs(logs, address(launch), keccak256("TokenLaunched(address,address,uint256,address,uint8,string,string)")) == 0,
            "no launch event"
        );

        // 累加而不是覆盖
        mintAccount.addLaunchCount(launch, address(firstToken), aliceMemberId, 1);
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 5, "accumulated");
        require(launch.issuedLaunchCount(address(firstToken)) == 7, "issued accumulated");
        require(launch.remainingLaunchCount(ROOT, aliceMemberId) == 0, "root stays untouched");
        require(launch.issuedLaunchCount(ROOT) == 0, "root issued stays untouched");
    }

    function testAddLaunchCountIssuedCountMatchesFold() public {
        mintAccount.addLaunchCount(launch, address(firstToken), aliceMemberId, 4);

        vm.recordLogs();
        mintAccount.addLaunchCount(launch, address(firstToken), aliceMemberId, 3);

        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 eventSelector = keccak256("LaunchCountAdded(address,uint256,uint256,uint256,uint256)");
        uint256 foldedIssued;
        uint256 seen;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(launch) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != eventSelector) continue;
            (uint256 count, uint256 issuedCount,) = abi.decode(logs[i].data, (uint256, uint256, uint256));
            require(count == 3, "event count");
            require(issuedCount == 7, "issuedCount equals fold");
            foldedIssued = issuedCount;
            ++seen;
        }
        require(seen == 1, "one event per successful add");
        require(foldedIssued == launch.issuedLaunchCount(address(firstToken)), "matches ledger");
    }

    function testAddLaunchCountRejectsUnauthorizedCaller() public {
        (bool ok, bytes memory data) = alice.forward(
            address(launch), abi.encodeWithSelector(ILaunch.addLaunchCount.selector, address(firstToken), aliceMemberId, 1)
        );
        require(!ok, "non mint caller must revert");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.NotMintContract.selector, address(alice)), "caller selector"
        );

        (ok, data) = carol.forward(
            address(launch), abi.encodeWithSelector(ILaunch.addLaunchCount.selector, address(firstToken), aliceMemberId, 1)
        );
        require(!ok, "another caller must revert");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.NotMintContract.selector, address(carol)), "caller selector"
        );

        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 0, "ledger untouched");
        require(launch.issuedLaunchCount(address(firstToken)) == 0, "issued untouched");
    }

    function testAddLaunchCountRejectsZeroCountAndUnregisteredToken() public {
        (bool ok, bytes memory data) = mintAccount.forward(
            address(launch), abi.encodeWithSelector(ILaunch.addLaunchCount.selector, address(firstToken), aliceMemberId, 0)
        );
        require(!ok, "zero count must revert");
        _expectData(data, abi.encodeWithSelector(ILaunchErrors.ZeroCount.selector), "zero count selector");

        FakeToken fake = new FakeToken(ROOT, "FAKE");
        (ok, data) = mintAccount.forward(
            address(launch), abi.encodeWithSelector(ILaunch.addLaunchCount.selector, address(fake), aliceMemberId, 1)
        );
        require(!ok, "unregistered token must revert");
        _expectData(
            data,
            abi.encodeWithSelector(ILaunchErrors.TokenNotRegistered.selector, address(fake)),
            "token selector"
        );

        (ok, data) = mintAccount.forward(
            address(launch), abi.encodeWithSelector(ILaunch.addLaunchCount.selector, EOA, aliceMemberId, 1)
        );
        require(!ok, "eoa token must revert");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.TokenNotRegistered.selector, EOA), "eoa token selector"
        );
    }

    function testAddLaunchCountEnforcesCommunityCap() public {
        mintAccount.addLaunchCount(launch, address(firstToken), aliceMemberId, MAX_LAUNCH_COUNT);
        require(launch.issuedLaunchCount(address(firstToken)) == MAX_LAUNCH_COUNT, "issued at cap");
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == MAX_LAUNCH_COUNT, "count at cap");
        // 上限只作用于代币维度，根父币维度始终为零
        require(launch.issuedLaunchCount(ROOT) == 0, "root issued stays zero");
        require(launch.remainingLaunchCount(ROOT, aliceMemberId) == 0, "root count stays zero");

        // 到达上限后任何增量都回滚，极端大值也不能以算术溢出收场
        (bool ok, bytes memory data) = mintAccount.forward(
            address(launch), abi.encodeWithSelector(ILaunch.addLaunchCount.selector, address(firstToken), aliceMemberId, 1)
        );
        require(!ok, "cap reached must revert");
        _expectData(
            data,
            abi.encodeWithSelector(ILaunchErrors.LaunchCountLimitExceeded.selector, address(firstToken), 1, 0),
            "cap payload"
        );

        (ok, data) = mintAccount.forward(
            address(launch),
            abi.encodeWithSelector(ILaunch.addLaunchCount.selector, address(firstToken), aliceMemberId, type(uint256).max)
        );
        require(!ok, "extreme count must revert");
        _expectData(
            data,
            abi.encodeWithSelector(
                ILaunchErrors.LaunchCountLimitExceeded.selector, address(firstToken), type(uint256).max, 0
            ),
            "extreme count payload"
        );

        require(launch.issuedLaunchCount(address(firstToken)) == MAX_LAUNCH_COUNT, "issued unchanged");

        // 消耗与融合都不释放累计上限
        _launchOk(alice, "AAA", address(firstToken), aliceMemberId);
        (ok, ) = _merge(alice, address(firstToken), aliceMemberId, bobMemberId, 1);
        require(ok, "merge after cap");
        require(launch.issuedLaunchCount(address(firstToken)) == MAX_LAUNCH_COUNT, "issued never decreases");

        (ok, data) = mintAccount.forward(
            address(launch), abi.encodeWithSelector(ILaunch.addLaunchCount.selector, address(firstToken), carolMemberId, 1)
        );
        require(!ok, "consumption does not free the cap");
        _expectData(
            data,
            abi.encodeWithSelector(ILaunchErrors.LaunchCountLimitExceeded.selector, address(firstToken), 1, 0),
            "cap payload after use"
        );
    }

    function testAddLaunchCountChecksPermissionThenParametersThenExistence() public {
        // 权限优先：非 Mint + count 为零
        (bool ok, bytes memory data) = alice.forward(
            address(launch), abi.encodeWithSelector(ILaunch.addLaunchCount.selector, address(firstToken), aliceMemberId, 0)
        );
        require(!ok, "permission before count");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.NotMintContract.selector, address(alice)), "permission before count"
        );

        // 参数优先于存在性：count 为零 + 未登记 token
        (ok, data) = mintAccount.forward(
            address(launch), abi.encodeWithSelector(ILaunch.addLaunchCount.selector, EOA, aliceMemberId, 0)
        );
        require(!ok, "count before token");
        _expectData(data, abi.encodeWithSelector(ILaunchErrors.ZeroCount.selector), "count before token");

        // 存在性优先于上限：未登记 token + 超过上限的次数
        (ok, data) = mintAccount.forward(
            address(launch),
            abi.encodeWithSelector(ILaunch.addLaunchCount.selector, EOA, aliceMemberId, type(uint256).max)
        );
        require(!ok, "token before cap");
        _expectData(data, abi.encodeWithSelector(ILaunchErrors.TokenNotRegistered.selector, EOA), "token before cap");
    }

    // ============ 根父币不是合法父币 ============

    function testAddLaunchCountNeverWritesRootLedger() public {
        _grantCount(address(firstToken), aliceMemberId, 1);
        address child = _launchOk(alice, "AAA", address(firstToken), aliceMemberId);

        require(launch.remainingLaunchCount(ROOT, aliceMemberId) == 0, "root never receives first token counts");
        require(launch.issuedLaunchCount(ROOT) == 0, "root issued stays zero");

        // 子币产生的次数只写入子币自己的账本
        _grantCount(child, aliceMemberId, 3);
        require(launch.remainingLaunchCount(child, aliceMemberId) == 3, "child count");
        require(launch.remainingLaunchCount(ROOT, aliceMemberId) == 0, "root unchanged by child counts");
        require(launch.issuedLaunchCount(ROOT) == 0, "root issued unchanged");
        require(launch.issuedLaunchCount(child) == 3, "child issued");
    }

    function testAddLaunchCountRejectsRootParentToken() public {
        (bool ok, bytes memory data) = mintAccount.forward(
            address(launch), abi.encodeWithSelector(ILaunch.addLaunchCount.selector, ROOT, aliceMemberId, 1)
        );
        require(!ok, "root parent must not accept direct writes");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.TokenNotRegistered.selector, ROOT), "token selector"
        );
        require(launch.remainingLaunchCount(ROOT, aliceMemberId) == 0, "root ledger untouched");
    }

    function testMergeRootLevelCountReverts() public {
        _grantCount(address(firstToken), aliceMemberId, 3);

        (bool ok, bytes memory data) = _merge(alice, ROOT, aliceMemberId, bobMemberId, 2);
        require(!ok, "root level merge must revert");
        _expectData(
            data, abi.encodeWithSelector(ILaunchErrors.TokenNotRegistered.selector, ROOT), "token selector"
        );
        require(launch.remainingLaunchCount(ROOT, aliceMemberId) == 0, "root ledger untouched");
        require(launch.remainingLaunchCount(address(firstToken), aliceMemberId) == 3, "community untouched");
    }

    function testLaunchRootLevelTokenReverts() public {
        RootTokenMock rootToken = new RootTokenMock("WETH");
        (Launch booted, LOVE20Token bootedToken, , uint256 memberId) =
            _bootSystemAtRoot(address(rootToken), "LOVE", carol, "dave");

        _grantCountAt(booted, address(bootedToken), memberId, 2);

        (bool ok, bytes memory data) = _launchAt(booted, carol, "AAA", address(rootToken), memberId);
        require(!ok, "root level launch must revert");
        _expectData(
            data,
            abi.encodeWithSelector(ILaunchErrors.ParentTokenNotRegistered.selector, address(rootToken)),
            "parent selector"
        );
        require(booted.remainingLaunchCount(address(bootedToken), memberId) == 2, "community count untouched");
        (address[] memory list, uint256 total) = booted.childTokens(address(rootToken), 0, 10, false);
        require(total == 1 && list[0] == address(bootedToken), "only the first token remains under root");
    }

    // ============ 分页查询 ============

    function testTokensPaginationBoundaries() public {
        _grantCount(address(firstToken), aliceMemberId, 2);
        address second = _launchOk(alice, "AAA", address(firstToken), aliceMemberId);
        address third = _launchOk(alice, "BBB", address(firstToken), aliceMemberId);

        (address[] memory list, uint256 total) = launch.tokens(0, 100, false);
        require(total == 3, "total count");
        require(list.length == 3, "full page");
        require(list[0] == address(firstToken), "index 0 is first token");
        require(list[1] == second && list[2] == third, "creation order");

        // limit 截断
        (list, total) = launch.tokens(0, 2, false);
        require(total == 3 && list.length == 2, "clamped page");
        require(list[0] == address(firstToken) && list[1] == second, "clamped content");

        // limit 为零返回空数组与真实总数
        (list, total) = launch.tokens(0, 0, false);
        require(total == 3 && list.length == 0, "zero limit");

        // offset 等于总数与超过总数都返回空数组与真实总数
        (list, total) = launch.tokens(3, 10, false);
        require(total == 3 && list.length == 0, "offset at total");
        (list, total) = launch.tokens(99, 10, false);
        require(total == 3 && list.length == 0, "offset beyond total");

        // 中间页
        (list, total) = launch.tokens(1, 10, false);
        require(total == 3 && list.length == 2 && list[0] == second, "tail page");

        // reverse 从新到旧
        (list, total) = launch.tokens(0, 100, true);
        require(total == 3 && list.length == 3, "reverse full page");
        require(list[0] == third && list[1] == second && list[2] == address(firstToken), "reverse order");
        (list, total) = launch.tokens(1, 2, true);
        require(total == 3 && list.length == 2 && list[0] == second && list[1] == address(firstToken), "reverse tail");
    }

    function testChildTokensPaginationAndUnknownParent() public {
        _grantCount(address(firstToken), aliceMemberId, 2);
        address childA = _launchOk(alice, "AAA", address(firstToken), aliceMemberId);
        address childB = _launchOk(alice, "BBB", address(firstToken), aliceMemberId);

        // 首币是其根父币的子币
        (address[] memory list, uint256 total) = launch.childTokens(ROOT, 0, 10, false);
        require(total == 1 && list.length == 1 && list[0] == address(firstToken), "first token is a child of root");

        (list, total) = launch.childTokens(address(firstToken), 0, 10, false);
        require(total == 2 && list.length == 2, "two children");
        require(list[0] == childA && list[1] == childB, "creation order");

        (list, total) = launch.childTokens(address(firstToken), 0, 1, true);
        require(total == 2 && list.length == 1 && list[0] == childB, "reverse clamped");

        (list, total) = launch.childTokens(address(firstToken), 2, 10, false);
        require(total == 2 && list.length == 0, "offset at total");

        // 未登记的父币地址返回空数组与零
        (list, total) = launch.childTokens(EOA, 0, 10, false);
        require(total == 0 && list.length == 0, "unknown parent");
        (list, total) = launch.childTokens(childA, 0, 10, false);
        require(total == 0 && list.length == 0, "leaf has no child");
    }

    function testChildTokensSpanMultipleLevels() public {
        _grantCount(address(firstToken), aliceMemberId, 1);
        address child = _launchOk(alice, "AAA", address(firstToken), aliceMemberId);

        _grantCount(child, aliceMemberId, 1);
        address grandChild = _launchOk(alice, "BBB", child, aliceMemberId);

        require(launch.parentToken(grandChild) == child, "grand child parent ledger");
        require(launch.isLOVE20Token(grandChild), "grand child registered");

        (address[] memory list, uint256 total) = launch.childTokens(child, 0, 10, false);
        require(total == 1 && list[0] == grandChild, "nested child list");

        (list, total) = launch.tokens(0, 10, false);
        require(total == 3 && list[2] == grandChild, "nested token order");
    }

    function testTokensByDistributorIncludesGenesisToken() public view {
        // 构造函数里的 distributor 是 LaunchInitParams.distributor（本测试合约），首币必须入列
        (address[] memory list, uint256 total) = launch.tokensByDistributor(address(this), 0, 10, false);
        require(total == 1 && list.length == 1, "genesis distributor has one token");
        require(list[0] == address(firstToken), "genesis token indexed by its distributor");

        // 尚未向该 distributor 发射子币
        (list, total) = launch.tokensByDistributor(SUB_DISTRIBUTOR, 0, 10, false);
        require(total == 0 && list.length == 0, "unused distributor is empty");

        // 零地址与未知 distributor 都是普通空键，不 revert
        (list, total) = launch.tokensByDistributor(address(0), 0, 10, false);
        require(total == 0 && list.length == 0, "zero distributor is empty");
        (list, total) = launch.tokensByDistributor(address(bob), 0, 10, false);
        require(total == 0 && list.length == 0, "unknown distributor is empty");
    }

    function testTokensByDistributorPaginationAndIsolation() public {
        _grantCount(address(firstToken), aliceMemberId, 4);
        address subA = _launchOkWithDistributor(alice, "AAA", address(firstToken), aliceMemberId, SUB_DISTRIBUTOR);
        address subB = _launchOkWithDistributor(alice, "BBB", address(firstToken), aliceMemberId, SUB_DISTRIBUTOR);
        address eoaA = _launchOkWithDistributor(alice, "CCC", address(firstToken), aliceMemberId, EOA);
        address subC = _launchOkWithDistributor(alice, "DDD", address(firstToken), aliceMemberId, SUB_DISTRIBUTOR);

        // 同一 distributor 的多次发射按创建顺序聚合，且不串入其他 distributor 的代币
        (address[] memory list, uint256 total) = launch.tokensByDistributor(SUB_DISTRIBUTOR, 0, 100, false);
        require(total == 3 && list.length == 3, "sub distributor full page");
        require(list[0] == subA && list[1] == subB && list[2] == subC, "creation order across launches");

        (list, total) = launch.tokensByDistributor(EOA, 0, 100, false);
        require(total == 1 && list.length == 1 && list[0] == eoaA, "eoa distributor isolated");

        (list, total) = launch.tokensByDistributor(address(this), 0, 100, false);
        require(total == 1 && list.length == 1 && list[0] == address(firstToken), "genesis distributor unchanged");

        // limit 截断
        (list, total) = launch.tokensByDistributor(SUB_DISTRIBUTOR, 0, 2, false);
        require(total == 3 && list.length == 2, "clamped page");
        require(list[0] == subA && list[1] == subB, "clamped content");

        // limit 为零返回空数组与真实总数
        (list, total) = launch.tokensByDistributor(SUB_DISTRIBUTOR, 0, 0, false);
        require(total == 3 && list.length == 0, "zero limit counts only");

        // offset 等于总数与超过总数都返回空数组与真实总数
        (list, total) = launch.tokensByDistributor(SUB_DISTRIBUTOR, 3, 10, false);
        require(total == 3 && list.length == 0, "offset at total");
        (list, total) = launch.tokensByDistributor(SUB_DISTRIBUTOR, 99, 10, false);
        require(total == 3 && list.length == 0, "offset beyond total");

        // 中间页
        (list, total) = launch.tokensByDistributor(SUB_DISTRIBUTOR, 1, 10, false);
        require(total == 3 && list.length == 2 && list[0] == subB && list[1] == subC, "tail page");

        // reverse 从新到旧，及其与 offset/limit 的组合
        (list, total) = launch.tokensByDistributor(SUB_DISTRIBUTOR, 0, 100, true);
        require(total == 3 && list.length == 3, "reverse full page");
        require(list[0] == subC && list[1] == subB && list[2] == subA, "reverse order");
        (list, total) = launch.tokensByDistributor(SUB_DISTRIBUTOR, 1, 2, true);
        require(total == 3 && list.length == 2 && list[0] == subB && list[1] == subA, "reverse tail");

        // 与 tokens(...) 一致：按 distributor 分组的并集等于全量列表
        (address[] memory all, uint256 allTotal) = launch.tokens(0, 100, false);
        require(allTotal == 5, "five tokens launched in total");
        require(all[0] == address(firstToken), "genesis first");
        require(all[1] == subA && all[2] == subB && all[3] == eoaA && all[4] == subC, "global creation order");
    }

    function testDistributorByTokenAddressTracksLaunchDistributors() public {
        _grantCount(address(firstToken), aliceMemberId, 3);
        address subA = _launchOkWithDistributor(alice, "AAA", address(firstToken), aliceMemberId, SUB_DISTRIBUTOR);
        address subB = _launchOkWithDistributor(alice, "BBB", address(firstToken), aliceMemberId, EOA);
        address subC =
            _launchOkWithDistributor(alice, "CCC", address(firstToken), aliceMemberId, address(distributor));

        require(launch.distributorByTokenAddress(subA) == SUB_DISTRIBUTOR, "sub A distributor");
        require(launch.distributorByTokenAddress(subB) == EOA, "sub B distributor");
        require(launch.distributorByTokenAddress(subC) == address(distributor), "sub C distributor");
        require(launch.parentToken(subA) == address(firstToken), "parent lookup unaffected");
    }

    function testTokensByDistributorCallbackObservesIndex() public {
        _grantCount(address(firstToken), aliceMemberId, 2);
        distributor.setProbe(launch);

        (bool ok, bytes memory data) = alice.forward(
            address(launch),
            _launchCalldata(
                "AAA",
                address(firstToken),
                aliceMemberId,
                address(distributor),
                DistributorMode.Callback,
                _emptyData()
            )
        );
        require(ok, "callback launch");
        address tokenAddress = abi.decode(data, (address));

        // 回调发生时，新索引已经与其余发射账本同批写入
        require(distributor.observedDistributorTotal() == 1, "distributor index visible before callback");
        require(
            distributor.observedTokenDistributor() == address(distributor), "token distributor visible before callback"
        );

        (address[] memory list, uint256 total) = launch.tokensByDistributor(address(distributor), 0, 10, false);
        require(total == 1 && list.length == 1 && list[0] == tokenAddress, "callback token indexed");
        require(launch.distributorByTokenAddress(tokenAddress) == address(distributor), "callback token distributor");
    }

    // ============ Helpers ============

    function _launchWithMember(LaunchInitParams memory params)
        private
        returns (Launch deployedLaunch, MemberNFT deployedMember)
    {
        address predictedMember = vm.computeCreateAddress(address(this), vm.getNonce(address(this)) + 1);
        params.memberNFTAddress = predictedMember;
        deployedLaunch = new Launch(params);
        deployedMember = new MemberNFT(
            BASE_DIVISOR, BYTES_THRESHOLD, MULTIPLIER, MAX_NAME_LENGTH, deployedLaunch.FIRST_TOKEN_ADDRESS()
        );
        require(address(deployedMember) == predictedMember, "member address mismatch");
    }

    function _validParams() private view returns (LaunchInitParams memory) {
        return _params(address(0), LAUNCH_AMOUNT, MAX_SUPPLY, "LOVE");
    }

    function _freshParams() private view returns (LaunchInitParams memory) {
        return _params(address(0), LAUNCH_AMOUNT, MAX_SUPPLY, "LOVE");
    }

    /// 统计某个 emitter 发出的指定 topic0 的日志条数，用于事件的反向断言
    function _countLogs(Vm.Log[] memory logs, address emitter, bytes32 topic0) private pure returns (uint256 count) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter == emitter && logs[i].topics.length != 0 && logs[i].topics[0] == topic0) {
                count += 1;
            }
        }
        return count;
    }

    function _params(
        address memberNFTAddress,
        uint256 launchAmount,
        uint256 maxSupply,
        string memory firstTokenSymbol
    ) private view returns (LaunchInitParams memory) {
        return LaunchInitParams({
            mintAddress: address(mintAccount),
            memberNFTAddress: memberNFTAddress,
            rootParentTokenAddress: ROOT,
            pairFactoryAddress: address(pairFactory),
            distributor: address(this),
            launchCountThresholdRatio: LAUNCH_COUNT_THRESHOLD_RATIO,
            maxLaunchCount: MAX_LAUNCH_COUNT,
            tokenSymbolLength: SYMBOL_LENGTH,
            launchAmount: launchAmount,
            maxSupply: maxSupply,
            name: "LOVE20",
            symbol: firstTokenSymbol
        });
    }

    function _paramsAtRoot(
        address memberNFTAddress,
        address rootParentTokenAddress,
        string memory firstTokenSymbol
    ) private view returns (LaunchInitParams memory) {
        LaunchInitParams memory params = _params(memberNFTAddress, LAUNCH_AMOUNT, MAX_SUPPLY, firstTokenSymbol);
        params.rootParentTokenAddress = rootParentTokenAddress;
        return params;
    }

    /// 独立部署一套 Launch + MemberNFT + 首币，并给调用者铸一个成员
    function _bootSystem(
        string memory firstTokenSymbol,
        Caller caller,
        string memory memberName
    ) private returns (Launch bootedLaunch, LOVE20Token bootedToken, MemberNFT bootedMember, uint256 memberId) {
        return _bootSystemAtRoot(ROOT, firstTokenSymbol, caller, memberName);
    }

    /// 同 _bootSystem，根父币换成可提供 symbol() 的地址
    function _bootSystemAtRoot(
        address rootParentTokenAddress,
        string memory firstTokenSymbol,
        Caller caller,
        string memory memberName
    ) private returns (Launch bootedLaunch, LOVE20Token bootedToken, MemberNFT bootedMember, uint256 memberId) {
        (bootedLaunch, bootedMember) =
            _launchWithMember(_paramsAtRoot(address(0), rootParentTokenAddress, firstTokenSymbol));
        bootedToken = LOVE20Token(bootedLaunch.FIRST_TOKEN_ADDRESS());
        _fundAndApprove(caller, bootedToken, bootedMember);
        (memberId, ) = caller.mintMember(bootedMember, memberName);
    }

    function _fundAndApprove(Caller caller, LOVE20Token token, MemberNFT memberNFT) private {
        require(token.transfer(address(caller), CALLER_FUNDING), "fund caller");
        caller.approveToken(address(token), address(memberNFT), type(uint256).max);
    }

    function _launchCalldata(
        string memory tokenSymbol,
        address parentTokenAddress,
        uint256 memberId,
        address distributorAddress,
        DistributorMode distributorMode,
        bytes memory data
    ) private pure returns (bytes memory) {
        return abi.encodeWithSelector(
            ILaunch.launchToken.selector,
            tokenSymbol,
            parentTokenAddress,
            memberId,
            distributorAddress,
            distributorMode,
            data
        );
    }

    function _emptyData() private pure returns (bytes memory) {
        return "";
    }

    /// 由任意字节构造符号字符串，用于非法 UTF-8 与码点边界用例
    function _symbolFromBytes(bytes memory raw) private pure returns (string memory) {
        return string(raw);
    }

    function _launch(
        Caller caller,
        string memory tokenSymbol,
        address parentTokenAddress,
        uint256 memberId
    ) private returns (bool, bytes memory) {
        return _launchAt(launch, caller, tokenSymbol, parentTokenAddress, memberId);
    }

    function _launchAt(
        Launch target,
        Caller caller,
        string memory tokenSymbol,
        address parentTokenAddress,
        uint256 memberId
    ) private returns (bool, bytes memory) {
        return caller.forward(
            address(target),
            _launchCalldata(
                tokenSymbol,
                parentTokenAddress,
                memberId,
                SUB_DISTRIBUTOR,
                DistributorMode.NoCallback,
                _emptyData()
            )
        );
    }

    function _launchOk(
        Caller caller,
        string memory tokenSymbol,
        address parentTokenAddress,
        uint256 memberId
    ) private returns (address) {
        return _launchOkAt(launch, caller, tokenSymbol, parentTokenAddress, memberId);
    }

    function _launchOkAt(
        Launch target,
        Caller caller,
        string memory tokenSymbol,
        address parentTokenAddress,
        uint256 memberId
    ) private returns (address tokenAddress) {
        (bool ok, bytes memory data) = _launchAt(target, caller, tokenSymbol, parentTokenAddress, memberId);
        require(ok, "launch failed");
        return abi.decode(data, (address));
    }

    function _launchOkWithDistributor(
        Caller caller,
        string memory tokenSymbol,
        address parentTokenAddress,
        uint256 memberId,
        address distributorAddress
    ) private returns (address tokenAddress) {
        (bool ok, bytes memory data) = caller.forward(
            address(launch),
            _launchCalldata(
                tokenSymbol, parentTokenAddress, memberId, distributorAddress, DistributorMode.NoCallback, _emptyData()
            )
        );
        require(ok, "launch with distributor failed");
        return abi.decode(data, (address));
    }

    function _merge(
        Caller caller,
        address tokenAddress,
        uint256 sourceMemberId,
        uint256 targetMemberId,
        uint256 count
    ) private returns (bool, bytes memory) {
        return caller.forward(
            address(launch),
            abi.encodeWithSelector(
                ILaunch.mergeLaunchCount.selector, tokenAddress, sourceMemberId, targetMemberId, count
            )
        );
    }

    function _grantCount(address tokenAddress, uint256 memberId, uint256 count) private {
        _grantCountAt(launch, tokenAddress, memberId, count);
    }

    function _grantCountAt(Launch target, address tokenAddress, uint256 memberId, uint256 count) private {
        mintAccount.addLaunchCount(target, tokenAddress, memberId, count);
    }

    function _requireConstructorRevert(LaunchInitParams memory params, bytes memory expected) private {
        vm.expectRevert(expected);
        new Launch(params);
    }

    function _revertOf(address target, bytes memory callData, string memory note) private returns (bytes memory) {
        (bool ok, bytes memory data) = target.call(callData);
        require(!ok, note);
        return data;
    }

    function _expectData(bytes memory data, bytes memory expected, string memory note) private pure {
        require(keccak256(data) == keccak256(expected), note);
    }

    function _invalidSymbolError(string memory symbol, uint256 expected) private pure returns (bytes memory) {
        uint256 length = bytes(symbol).length;
        if (length != expected) {
            return abi.encodeWithSelector(ILaunchErrors.InvalidTokenSymbolLength.selector, length, expected);
        }
        return abi.encodeWithSelector(ILaunchErrors.InvalidTokenSymbolCharacters.selector);
    }

    /// E1：首币构造期的 `TokenMinted` 先于 `GenesisTokenCreated`，且事件地址等于部署地址。
    function testGenesisOrdersTokenMintedBeforeCreation() public {
        LaunchInitParams memory params = _freshParams();

        vm.recordLogs();
        Launch freshLaunch = new Launch(params);
        Vm.Log[] memory logs = vm.getRecordedLogs();

        address firstTokenAddress = freshLaunch.FIRST_TOKEN_ADDRESS();
        bytes32 mintedTopic = keccak256("TokenMinted(address,uint256)");
        bytes32 createdTopic = keccak256("GenesisTokenCreated(address,address,address,string,string)");
        uint256 mintedIndex = type(uint256).max;
        uint256 createdIndex = type(uint256).max;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics.length == 0) continue;
            if (logs[i].emitter == firstTokenAddress && logs[i].topics[0] == mintedTopic) {
                if (mintedIndex == type(uint256).max) mintedIndex = i;
            }
            if (logs[i].emitter == address(freshLaunch) && logs[i].topics[0] == createdTopic) {
                require(
                    logs[i].topics[1] == bytes32(uint256(uint160(firstTokenAddress))),
                    "creation event carries the deployed address"
                );
                createdIndex = i;
            }
        }
        require(mintedIndex != type(uint256).max, "missing TokenMinted");
        require(createdIndex != type(uint256).max, "missing GenesisTokenCreated");
        require(mintedIndex < createdIndex, "mint precedes creation");
    }
}
