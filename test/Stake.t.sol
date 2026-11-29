// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Stake} from "../src/Stake.sol";
import {DexConfig, IStakeEvents} from "../src/interfaces/IStake.sol";
import {IStakeErrors} from "../src/interfaces/IStake.sol";
import {IERC721Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {LOVE20Token} from "../src/LOVE20Token.sol";
import {MemberNFT} from "../src/MemberNFT.sol";
import {MockLaunch, MockPairFactory, MockPhase, MockSubmit, MockVote} from "./utils/StakeMocks.sol";

/// @notice Mock contracts for testing

/// Mock Router for swapping
contract MockRouter {
    function getAmountsOut(uint256 amountIn, address[] calldata) external pure returns (uint256[] memory amounts) {
        amounts = new uint256[](2);
        amounts[0] = amountIn;
        amounts[1] = amountIn; // 1:1 swap for simplicity
    }

    function swapExactTokensForTokens(
        uint256 amountIn,
        uint256,
        address[] calldata path,
        address to,
        uint256
    ) external returns (uint256[] memory amounts) {
        MockPair pair = MockPair(MockPairFactory(Stake(msg.sender).PAIR_FACTORY_ADDRESS()).getPair(path[0], path[1]));
        LOVE20Token(path[0]).transferFrom(msg.sender, address(pair), amountIn);
        pair.swap(path[1] == pair.token0() ? amountIn : 0, path[1] == pair.token1() ? amountIn : 0, to, "");
        amounts = new uint256[](2);
        amounts[0] = amountIn;
        amounts[1] = amountIn;
    }
}

/// Mock Pair contract
contract MockPair {
    address public token0;
    address public token1;
    uint256 private _reserve0;
    uint256 private _reserve1;
    uint256 private _totalSupply;
    mapping(address => uint256) private _balances;

    constructor(address token0_, address token1_) {
        token0 = token0_;
        token1 = token1_;
    }

    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast) {
        reserve0 = uint112(_reserve0);
        reserve1 = uint112(_reserve1);
        blockTimestampLast = uint32(block.timestamp);
    }

    function totalSupply() external view returns (uint256) {
        return _totalSupply;
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _balances[msg.sender] -= amount;
        _balances[to] += amount;
        return true;
    }

    function setReserves(uint256 reserve0_, uint256 reserve1_) external {
        _reserve0 = reserve0_;
        _reserve1 = reserve1_;
    }

    function mint(address to) external returns (uint256 liquidity) {
        // Simple LP minting: sqrt(token0 * token1)
        LOVE20Token token0Contract = LOVE20Token(token0);
        LOVE20Token token1Contract = LOVE20Token(token1);

        uint256 balance0 = token0Contract.balanceOf(address(this));
        uint256 balance1 = token1Contract.balanceOf(address(this));

        uint256 amount0 = balance0 - _reserve0;
        uint256 amount1 = balance1 - _reserve1;

        if (_totalSupply == 0) {
            liquidity = _sqrt(amount0 * amount1);
        } else {
            liquidity = _min(
                (amount0 * _totalSupply) / _reserve0,
                (amount1 * _totalSupply) / _reserve1
            );
        }

        require(liquidity > 0, "INSUFFICIENT_LIQUIDITY_MINTED");

        _reserve0 = balance0;
        _reserve1 = balance1;
        _totalSupply += liquidity;
        _balances[to] += liquidity;

        return liquidity;
    }

    function burn(address to) external returns (uint256 amount0, uint256 amount1) {
        LOVE20Token token0Contract = LOVE20Token(token0);
        LOVE20Token token1Contract = LOVE20Token(token1);

        uint256 liquidity = _balances[address(this)];
        require(liquidity > 0, "INSUFFICIENT_LIQUIDITY");

        // Calculate amounts proportional to liquidity
        amount0 = (liquidity * _reserve0) / _totalSupply;
        amount1 = (liquidity * _reserve1) / _totalSupply;

        require(amount0 > 0 && amount1 > 0, "INSUFFICIENT_LIQUIDITY_BURNED");

        _balances[address(this)] -= liquidity;
        _totalSupply -= liquidity;
        _reserve0 -= amount0;
        _reserve1 -= amount1;

        // Transfer tokens out
        require(token0Contract.transfer(to, amount0), "Transfer failed");
        require(token1Contract.transfer(to, amount1), "Transfer failed");
    }

    function swap(uint256 amount0Out, uint256 amount1Out, address to, bytes calldata) external {
        if (amount0Out != 0) LOVE20Token(token0).transfer(to, amount0Out);
        if (amount1Out != 0) LOVE20Token(token1).transfer(to, amount1Out);
        _reserve0 = LOVE20Token(token0).balanceOf(address(this));
        _reserve1 = LOVE20Token(token1).balanceOf(address(this));
    }

    function _sqrt(uint256 y) private pure returns (uint256 z) {
        if (y > 3) {
            z = y;
            uint256 x = y / 2 + 1;
            while (x < z) {
                z = x;
                x = (y / x + x) / 2;
            }
        } else if (y != 0) {
            z = 1;
        }
    }

    function _min(uint256 a, uint256 b) private pure returns (uint256) {
        return a < b ? a : b;
    }
}

contract TaxedStakeParent is ERC20 {
    address public taxedRecipient;
    constructor(address owner) ERC20("Taxed parent", "TAX") { _mint(owner, 1000e18); }
    function setTaxedRecipient(address recipient) external { taxedRecipient = recipient; }
    function _update(address from, address to, uint256 amount) internal override {
        uint256 fee = from != address(0) && to == taxedRecipient ? amount / 10 : 0;
        super._update(from, to, amount - fee);
        if (fee != 0) super._update(from, address(0), fee);
    }
}

contract StakeTest {
    // Constants
    uint256 private constant BASE_DIVISOR = 1e8;
    uint256 private constant BYTES_THRESHOLD = 7;
    uint256 private constant MULTIPLIER = 10;
    uint256 private constant MAX_NAME_LENGTH = 32;
    uint256 private constant PROMISED_WAITING_PHASES_MIN = 1;
    uint256 private constant PROMISED_WAITING_PHASES_MAX = 100;
    uint256 private constant FEE_SETTLEMENT_RATIO = 1e15;
    uint256 private constant BOOST_STAKE_SUPPLY_FACTOR = 2;
    uint256 private constant BOOST_STAKE_MULTIPLIER = 5;

    // Core contracts
    Stake public stake;
    MemberNFT public memberNFT;
    MockPhase public phase;
    MockVote public vote;
    MockSubmit public mockSubmit;
    MockLaunch public mockLaunch;
    MockRouter public router;
    MockPairFactory public pairFactory;

    // Tokens
    LOVE20Token public parentToken;
    LOVE20Token public childToken;
    MockPair public pair;

    // Test accounts
    address public owner1 = address(0x1001);
    address public owner2 = address(0x1002);

    uint256 public memberId1;
    uint256 public memberId2;
    uint256 public memberId3;

    function setUp() public {
        // Deploy mock dependencies
        phase = new MockPhase();
        phase.setPhase(1);

        vote = new MockVote();
        mockSubmit = new MockSubmit();
        mockLaunch = new MockLaunch();
        vote.setSubmitAddress(address(mockSubmit));
        router = new MockRouter();
        pairFactory = new MockPairFactory();

        // Deploy parent token (root token)
        parentToken = new LOVE20Token(
            "Parent Token",
            "PARENT",
            1000000e18, // initial supply
            2000000e18, // max supply
            address(this), // distributor
            address(this), // minter
            address(this) // parent is a code-bearing test contract
        );

        // Deploy MemberNFT with the parent token as fee token
        memberNFT = new MemberNFT(BASE_DIVISOR, BYTES_THRESHOLD, MULTIPLIER, MAX_NAME_LENGTH, address(parentToken));

        // Deploy child token
        childToken = new LOVE20Token(
            "Child Token",
            "CHILD",
            1000000e18,
            2000000e18,
            address(this),
            address(this),
            address(parentToken) // parent token
        );
        mockLaunch.register(address(childToken));

        // Deploy pair
        pair = new MockPair(address(childToken), address(parentToken));
        pair.setReserves(100000e18, 100000e18);

        // Register pair in factory
        pairFactory.setPair(address(childToken), address(parentToken), address(pair));

        // Deploy Stake
        stake = new Stake(
                address(phase),
                address(memberNFT),
                address(vote),
                address(mockLaunch),
                DexConfig({router: address(router), pairFactory: address(pairFactory), swapFeeForLpRatio: 2500000000000000, swapFeeForProtocolRatio: 500000000000000}),
                PROMISED_WAITING_PHASES_MIN,
                PROMISED_WAITING_PHASES_MAX,
                FEE_SETTLEMENT_RATIO,
                BOOST_STAKE_SUPPLY_FACTOR,
                BOOST_STAKE_MULTIPLIER
            );

        // Fund test accounts
        parentToken.transfer(owner1, 100000e18);
        parentToken.transfer(owner2, 100000e18);
        childToken.transfer(owner1, 100000e18);
        childToken.transfer(owner2, 100000e18);

        // Transfer initial liquidity to pair
        childToken.transfer(address(pair), 100000e18);
        parentToken.transfer(address(pair), 100000e18);

        // Mint member NFTs
        vm().prank(owner1);
        parentToken.approve(address(memberNFT), type(uint256).max);
        vm().prank(owner1);
        (memberId1, ) = memberNFT.mint("owner1");

        vm().prank(owner2);
        parentToken.approve(address(memberNFT), type(uint256).max);
        vm().prank(owner2);
        (memberId2, ) = memberNFT.mint("owner2");

        vm().prank(owner1);
        (memberId3, ) = memberNFT.mint("owner3");
    }

    // ============ Helper Functions ============

    function vm() private pure returns (Vm) {
        return Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    }

    function stakeAsOwner(
        address owner,
        uint256 memberId,
        uint256 tokenAmount,
        uint256 parentAmount,
        uint256 promisedPhases
    ) internal returns (uint256 govPowerAdded, uint256 liquiditySharesAdded) {
        vm().prank(owner);
        childToken.approve(address(stake), tokenAmount);
        vm().prank(owner);
        parentToken.approve(address(stake), parentAmount);

        vm().prank(owner);
        return stake.stakeLiquidity(
            address(childToken),
            tokenAmount,
            parentAmount,
            promisedPhases,
            memberId,
            type(uint256).max
        );
    }

    function _govPower(address tokenAddress, uint256 memberId) internal view returns (uint256) {
        return stake.govPower(tokenAddress, phase.currentPhase(), memberId);
    }

    function _totalGovPower(address tokenAddress) internal view returns (uint256) {
        return stake.totalGovPower(tokenAddress, phase.currentPhase());
    }

    struct StakeWithdrawnEventData {
        uint256 promisedWaitingPhases;
        uint256 liquidityShares;
        uint256 tokenAmountForLiquidity;
        uint256 parentTokenAmountForLiquidity;
        uint256 boostShares;
        uint256 withdrawableLpBurned;
        uint256 withdrawableLpToMember;
        uint256 totalLiquidityShares;
        uint256 totalBoostShares;
        uint256 totalWithdrawableLp;
    }

    /// @dev The struct mirrors the payload field order, so `abi.decode` needs no tuple unpacking:
    ///      a twelve-field flat decode would exceed the legacy code generator's stack anyway.
    struct LiquidityStakedEventData {
        address caller;
        address memberOwner;
        uint256 tokenAmount;
        uint256 parentTokenAmount;
        uint256 promisedWaitingPhases;
        uint256 prevPromisedWaitingPhases;
        uint256 govPowerAdded;
        uint256 liquiditySharesAdded;
        uint256 liquidityShares;
        uint256 totalLiquidityShares;
        uint256 totalGovPower;
        uint256 totalWithdrawableLp;
    }

    function _decodeLiquidityStaked(bytes memory data)
        internal
        pure
        returns (LiquidityStakedEventData memory eventData)
    {
        return abi.decode(data, (LiquidityStakedEventData));
    }

    struct BoostStakedEventData {
        address caller;
        address memberOwner;
        uint256 boostAmount;
        uint256 promisedWaitingPhases;
        uint256 prevPromisedWaitingPhases;
        uint256 govPowerAdded;
        uint256 govPower;
        uint256 boostShares;
        uint256 totalBoostShares;
        uint256 totalValidBoostShares;
        uint256 totalGovPower;
    }

    function _decodeBoostStaked(bytes memory data) internal pure returns (BoostStakedEventData memory eventData) {
        return abi.decode(data, (BoostStakedEventData));
    }

    function _decodeStakeWithdrawn(bytes memory data)
        internal
        pure
        returns (StakeWithdrawnEventData memory eventData)
    {
        uint256[10] memory values = abi.decode(data, (uint256[10]));
        eventData.promisedWaitingPhases = values[0];
        eventData.liquidityShares = values[1];
        eventData.tokenAmountForLiquidity = values[2];
        eventData.parentTokenAmountForLiquidity = values[3];
        eventData.boostShares = values[4];
        eventData.withdrawableLpBurned = values[5];
        eventData.withdrawableLpToMember = values[6];
        eventData.totalLiquidityShares = values[7];
        eventData.totalBoostShares = values[8];
        eventData.totalWithdrawableLp = values[9];
    }

    function _withdrawnLp(bytes memory data)
        internal
        pure
        returns (uint256 withdrawableLpBurned, uint256 withdrawableLpToMember)
    {
        StakeWithdrawnEventData memory eventData = _decodeStakeWithdrawn(data);
        return (eventData.withdrawableLpBurned, eventData.withdrawableLpToMember);
    }

    function testStakeRejectsTaxedParentAtBothTransferBoundaries() external {
        TaxedStakeParent taxedParent = new TaxedStakeParent(owner1);
        LOVE20Token child = new LOVE20Token("Child", "CH", 1000e18, 2000e18, owner1, address(this), address(taxedParent));
        MockPair taxedPair = new MockPair(address(child), address(taxedParent));
        mockLaunch.register(address(child));
        pairFactory.setPair(address(child), address(taxedParent), address(taxedPair));
        vm().prank(owner1);
        child.approve(address(stake), type(uint256).max);
        vm().prank(owner1);
        taxedParent.approve(address(stake), type(uint256).max);
        for (uint256 i; i < 2; i++) {
            taxedParent.setTaxedRecipient(i == 0 ? address(stake) : address(taxedPair));
            vm().prank(owner1);
            vm().expectRevert(abi.encodeWithSelector(IStakeErrors.InexactTokenTransfer.selector, address(taxedParent), 100e18, 90e18));
            stake.stakeLiquidity(address(child), 100e18, 100e18, 10, memberId1, block.timestamp);
            require(taxedParent.balanceOf(owner1) == 1000e18, "failed transfer fully rolls back");
        }
    }

    function testFuzzLpBurnRejectsTaxedParentAtRecipient(bool feeSettlement) external {
        TaxedStakeParent taxedParent = new TaxedStakeParent(owner1);
        LOVE20Token child = new LOVE20Token("Child", "CH", 1000e18, 2000e18, owner1, address(this), address(taxedParent));
        MockPair taxedPair = new MockPair(address(child), address(taxedParent));
        mockLaunch.register(address(child));
        pairFactory.setPair(address(child), address(taxedParent), address(taxedPair));
        vm().prank(owner1);
        child.approve(address(stake), type(uint256).max);
        vm().prank(owner1);
        taxedParent.approve(address(stake), type(uint256).max);
        vm().prank(owner1);
        stake.stakeLiquidity(address(child), 100e18, 100e18, 10, memberId1, block.timestamp);

        if (feeSettlement) {
            vm().prank(owner1);
            child.transfer(address(taxedPair), 100e18);
            vm().prank(owner1);
            taxedParent.transfer(address(taxedPair), 100e18);
            taxedPair.setReserves(200e18, 200e18);
            taxedParent.setTaxedRecipient(address(stake));
        } else {
            vm().prank(owner1);
            stake.unstake(address(child), memberId1);
            phase.setPhase(12);
            taxedParent.setTaxedRecipient(owner1);
        }
        uint256 expectedAmount = feeSettlement ? 2e17 : 100e18;
        uint256 pairBalance = taxedParent.balanceOf(address(taxedPair));
        vm().prank(owner1);
        vm().expectRevert(abi.encodeWithSelector(
            IStakeErrors.InexactTokenTransfer.selector, address(taxedParent), expectedAmount, expectedAmount * 9 / 10
        ));
        if (feeSettlement) stake.settleFees(address(child));
        else stake.withdraw(address(child), memberId1, block.timestamp);
        require(taxedParent.balanceOf(address(taxedPair)) == pairBalance, "LP burn rolls back");
        (uint256 shares,,,,,,) = stake.memberStake(address(child), memberId1);
        require(shares == 100e18, "stake accounting rolls back");
    }

    function testOwnerCanIncreaseCommitmentWithoutAddingStake() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        (uint256 shares,,,,,,) = stake.memberStake(address(childToken), memberId1);
        phase.setPhase(2);
        vm().prank(owner2);
        vm().expectRevert(abi.encodeWithSelector(IStakeErrors.NotMemberOwner.selector, memberId1));
        stake.increasePromisedWaitingPhases(address(childToken), memberId1, 20);
        vm().prank(owner1);
        uint256 added = stake.increasePromisedWaitingPhases(address(childToken), memberId1, 20);
        require(added == shares * 10, "governance weight updated without a deposit");
        require(stake.govPower(address(childToken), 1, memberId1) == shares * 10, "past round unchanged");
        require(stake.govPower(address(childToken), 2, memberId1) == shares * 20, "current round increased");
        vm().prank(owner1);
        vm().expectRevert(abi.encodeWithSelector(IStakeErrors.PromisedWaitingPhasesDecreased.selector, 10, 20));
        stake.increasePromisedWaitingPhases(address(childToken), memberId1, 10);
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);
        vm().prank(owner1);
        vm().expectRevert(abi.encodeWithSelector(IStakeErrors.UnstakeAlreadyRequested.selector, address(childToken), memberId1));
        stake.increasePromisedWaitingPhases(address(childToken), memberId1, 30);
    }

    /// Increasing the commitment from 7 to 23 with a 1000e18-share position must emit the exact
    /// indexed keys and payload: round 1, previous 7, new value 23 and a 16_000e18 power delta.
    /// The numbers intentionally differ from each other so a field swap cannot pass.
    function testIncreasePromisedWaitingPhasesEmitsExactEvent() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 7);

        vm().expectEmit(true, true, false, true, address(stake));
        emit IStakeEvents.PromisedWaitingPhasesIncreased({
            tokenAddress: address(childToken),
            memberId: memberId1,
            round: 1,
            previous: 7,
            promisedWaitingPhases: 23,
            govPowerAdded: 16_000e18
        });
        vm().prank(owner1);
        uint256 added = stake.increasePromisedWaitingPhases(address(childToken), memberId1, 23);
        require(added == 16_000e18, "event delta equals the returned governance power");
        require(stake.govPower(address(childToken), 1, memberId1) == 23_000e18, "round power increased");
    }

    /// An equal request is not a no-op: the event must still fire with a zero delta, the call
    /// must return zero and the stored governance power must stay unchanged.
    function testIncreasePromisedWaitingPhasesToSameValueEmitsZeroDelta() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 17);
        uint256 govPowerBefore = stake.govPower(address(childToken), 1, memberId1);

        vm().expectEmit(true, true, false, true, address(stake));
        emit IStakeEvents.PromisedWaitingPhasesIncreased({
            tokenAddress: address(childToken),
            memberId: memberId1,
            round: 1,
            previous: 17,
            promisedWaitingPhases: 17,
            govPowerAdded: 0
        });
        vm().prank(owner1);
        uint256 added = stake.increasePromisedWaitingPhases(address(childToken), memberId1, 17);
        require(added == 0, "an equal request adds no governance power");
        require(stake.govPower(address(childToken), 1, memberId1) == govPowerBefore, "power unchanged");
    }

    function testFundOperationsRejectExpiredDeadlineBeforeMovingFunds() external {
        uint256 expired = block.timestamp - 1;
        bytes memory expected = abi.encodeWithSelector(IStakeErrors.DeadlineExpired.selector, expired);
        _expectRevertData(address(stake), abi.encodeWithSelector(Stake.stakeLiquidity.selector, address(childToken), 1, 1, 10, memberId1, expired), expected, "liquidity expired");
        _expectRevertData(address(stake), abi.encodeWithSelector(Stake.stakeBoost.selector, address(childToken), 1, 10, memberId1, expired), expected, "boost expired");
        _expectRevertData(address(stake), abi.encodeWithSelector(Stake.withdraw.selector, address(childToken), memberId1, expired), expected, "withdraw expired");
    }

    function _expectRevertData(
        address target,
        bytes memory callData,
        bytes memory expected,
        string memory note
    ) private {
        (bool success, bytes memory data) = target.call(callData);
        require(!success, note);
        require(keccak256(data) == keccak256(expected), note);
    }

    function _revertedWith(address caller, bytes memory callData, bytes memory expected)
        private
        returns (bool)
    {
        vm().prank(caller);
        (bool success, bytes memory data) = address(stake).call(callData);
        return !success && keccak256(data) == keccak256(expected);
    }

    // ============ Constructor Tests ============

    function testInitializesCorrectly() external view {
        require(stake.PHASE_ADDRESS() == address(phase), "Phase address mismatch");
        require(stake.MEMBER_NFT_ADDRESS() == address(memberNFT), "MemberNFT address mismatch");
        require(stake.VOTE_ADDRESS() == address(vote), "Vote address mismatch");
        require(stake.LAUNCH_ADDRESS() == address(mockLaunch), "Launch address mismatch");
        require(stake.ROUTER_ADDRESS() == address(router), "Router address mismatch");
        require(stake.PAIR_FACTORY_ADDRESS() == address(pairFactory), "PairFactory address mismatch");
        require(stake.PROMISED_WAITING_PHASES_MIN() == PROMISED_WAITING_PHASES_MIN, "Min phases mismatch");
        require(stake.PROMISED_WAITING_PHASES_MAX() == PROMISED_WAITING_PHASES_MAX, "Max phases mismatch");
        require(stake.FEE_SETTLEMENT_RATIO() == FEE_SETTLEMENT_RATIO, "Fee ratio mismatch");
        require(stake.BOOST_STAKE_SUPPLY_FACTOR() == BOOST_STAKE_SUPPLY_FACTOR, "Boost supply factor mismatch");
        require(stake.BOOST_STAKE_MULTIPLIER() == BOOST_STAKE_MULTIPLIER, "Boost multiplier mismatch");
        require(stake.LIQUIDITY_TOKEN_EQUIVALENCE_FACTOR() == 2, "Equivalence factor mismatch");
    }


    // ============ Stake Liquidity Tests ============

    function testStakeLiquidityBasic() external {
        (uint256 govPowerAdded, uint256 liquiditySharesAdded) =
            stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        require(govPowerAdded > 0, "Governance power should be added");
        require(liquiditySharesAdded > 0, "Liquidity shares should be added");

        (uint256 shares, , uint256 promisedPhases, , , ,) =
            stake.memberStake(address(childToken), memberId1);

        require(shares == liquiditySharesAdded, "Shares mismatch");
        require(promisedPhases == 10, "Promised phases mismatch");
    }


    function testStakeLiquidityRevertsAtRoundZero() external {
        phase.setPhase(0);

        vm().prank(owner1);
        childToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(childToken), 1000e18, 1000e18, 10, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.StakeNotStarted.selector),
            "Should revert at round zero"
        );
    }

    function testStakeBoostRevertsAtRoundZero() external {
        phase.setPhase(0);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.stakeBoost.selector, address(childToken), 100e18, 10, memberId1, type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.StakeNotStarted.selector),
            "Should revert at round zero"
        );
    }

    function testStakeLiquidityRevertsWithInvalidPromisedPhases() external {
        // Too low
        vm().prank(owner1);
        childToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(childToken), 1000e18, 1000e18, 0, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.InvalidPromisedWaitingPhases.selector, 0, 1, 100),
            "Should revert with promised phases too low"
        );

        // Too high
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(childToken), 1000e18, 1000e18, 101, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.InvalidPromisedWaitingPhases.selector, 101, 1, 100),
            "Should revert with promised phases too high"
        );
    }

    function testStakeLiquidityRevertsWithZeroAmount() external {
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(childToken), 0, 1000e18, 10, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.ZeroTokenAmount.selector),
            "Should revert with zero token amount"
        );

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(childToken), 1000e18, 0, 10, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.ZeroParentTokenAmount.selector),
            "Should revert with zero parent amount"
        );
    }

    function testStakeLiquidityIncreasesPromisedPhases() external {
        // First stake with 5 phases
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 5);

        (uint256 shares1, , uint256 phases1, , , ,) = stake.memberStake(address(childToken), memberId1);
        require(phases1 == 5, "Should have 5 promised phases");

        uint256 govPower1 = _govPower(address(childToken), memberId1);
        require(govPower1 == shares1 * 5, "Governance power should match shares * phases");

        // Stake again with 10 phases (increase)
        (uint256 govPowerAdded, uint256 sharesAdded) = stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        (uint256 shares2, , uint256 phases2, , , ,) = stake.memberStake(address(childToken), memberId1);
        require(phases2 == 10, "Should have updated to 10 promised phases");
        require(shares2 == shares1 + sharesAdded, "Shares should accumulate");

        uint256 govPower2 = _govPower(address(childToken), memberId1);
        require(govPower2 == shares2 * 10, "Governance power should reflect new phases");
        require(govPowerAdded == shares2 * 10 - shares1 * 5, "Governance power added should be correct");
    }

    function testStakeLiquidityRevertsWhenDecreasingPromisedPhases() external {
        // First stake with 10 phases
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Try to stake again with 5 phases (decrease)
        vm().prank(owner1);
        childToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(childToken), 1000e18, 1000e18, 5, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.PromisedWaitingPhasesDecreased.selector, 5, 10),
            "Should revert when decreasing promised phases"
        );
    }

    // ============ Boost Tests ============

    function testStakeBoostBasic() external {
        // First stake some liquidity
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        uint256 boostAmount = 500e18;
        vm().prank(owner1);
        childToken.approve(address(stake), boostAmount);

        vm().prank(owner1);
        uint256 govPowerAdded = stake.stakeBoost(address(childToken), boostAmount, 10, memberId1, type(uint256).max);

        require(govPowerAdded == 0, "No governance power added when phases don't increase");

        (uint256 shares, uint256 boostShares, , , , ,) = stake.memberStake(address(childToken), memberId1);
        require(boostShares == boostAmount, "Boost shares should match amount");
        require(shares > 0, "Liquidity shares should remain");
    }


    function testStakeBoostRevertsWithoutLiquidity() external {
        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.stakeBoost.selector, address(childToken), 500e18, 10, memberId1, type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.NoStakedLiquidity.selector, address(childToken), memberId1),
            "Should revert when no liquidity staked"
        );
    }

    function testStakeBoostIncreasesGovPower() external {
        // First stake with 5 phases
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 5);

        (uint256 shares, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        uint256 govPowerBefore = _govPower(address(childToken), memberId1);

        // Boost with increased phases
        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);

        vm().prank(owner1);
        uint256 govPowerAdded = stake.stakeBoost(address(childToken), 500e18, 10, memberId1, type(uint256).max);

        uint256 govPowerAfter = _govPower(address(childToken), memberId1);
        require(govPowerAdded == shares * 5, "Should add governance power for phase increase");
        require(govPowerAfter == govPowerBefore + govPowerAdded, "Governance power should increase");
    }

    // ============ Unstake Tests ============

    function testUnstakeMarksForWithdrawal() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        (, , , uint256 unlockBefore, , ,) = stake.memberStake(address(childToken), memberId1);
        require(unlockBefore == 0, "Should not be unlocking yet");

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        (, , , uint256 unlockAfter, , ,) = stake.memberStake(address(childToken), memberId1);
        require(unlockAfter == 1, "Should mark unlock at current phase");

        uint256 govPower = _govPower(address(childToken), memberId1);
        require(govPower == 0, "Governance power should be zero after unstake");
    }

    function testUnstakeRevertsIfAlreadyRequested() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        require(_revertedWith(
            owner1,
            abi.encodeWithSelector(Stake.unstake.selector, address(childToken), memberId1),
            abi.encodeWithSelector(IStakeErrors.UnstakeAlreadyRequested.selector, address(childToken), memberId1)
        ), "Should revert on second unstake request");
    }

    function testUnstakeRevertsIfMemberVotedInCurrentRound() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vote.setVoteAmount(address(childToken), 1, memberId1, 100);

        vm().prank(owner1);
        vm().expectRevert(
            abi.encodeWithSelector(IStakeErrors.GovPowerUsed.selector, address(childToken), 1, memberId1)
        );
        stake.unstake(address(childToken), memberId1);

        (, , , uint256 unlockPhase, , ,) = stake.memberStake(address(childToken), memberId1);
        require(unlockPhase == 0, "Unlock must not be recorded");
        require(_govPower(address(childToken), memberId1) > 0, "Governance power must stay live");
    }

    function testUnstakeRevertsIfMemberSubmittedInCurrentRound() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        mockSubmit.setProposalIdBySubmitter(address(childToken), 1, memberId1, 7);

        require(
            _revertedWith(
                owner1,
                abi.encodeWithSelector(Stake.unstake.selector, address(childToken), memberId1),
                abi.encodeWithSelector(IStakeErrors.GovPowerUsed.selector, address(childToken), 1, memberId1)
            ),
            "Should revert when the member submitted in the current round"
        );
    }

    function testUnstakeSucceedsWhenGovPowerWasUsedInAPreviousRound() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vote.setVoteAmount(address(childToken), 1, memberId1, 100);
        phase.setPhase(2);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        (, , , uint256 unlockPhase, , ,) = stake.memberStake(address(childToken), memberId1);
        require(unlockPhase == 2, "Unlock should be recorded in the current round");
    }

    // ============ Withdraw Tests ============

    function testWithdrawRevertsBeforeWaitingPeriod() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        // Try to withdraw before waiting period ends
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.withdraw.selector, address(childToken), memberId1, type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.UnlockRoundNotReached.selector, 1, 11),
            "Should revert before waiting period"
        );
    }

    function testWithdrawAtExactWaitingPeriodEndReverts() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Unstake at phase 1
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        // Move to phase 11 (exactly unlockRequestPhase + promisedWaitingPhases)
        phase.setPhase(11);

        // Should still revert at exact boundary
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.withdraw.selector, address(childToken), memberId1, type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.UnlockRoundNotReached.selector, 11, 11),
            "Should revert at exact waiting period boundary"
        );
    }

    function testWithdrawSucceedsAfterWaitingPeriod() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        // Move to phase 12 (one phase after the boundary)
        phase.setPhase(12);

        // Should succeed
        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId1, type(uint256).max);

        // Verify cleared
        (uint256 shares, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        require(shares == 0, "Shares should be cleared after withdraw");
    }

    function testDustWithdrawalReturnsBoostAndClearsShares() external {
        stakeAsOwner(owner1, memberId1, 100e18, 100e18, 1);
        (, uint256 tinyShares) = stakeAsOwner(owner1, memberId3, 1001, 1001, 1);
        require(tinyShares == 1, "expected one LP share");
        (uint256 memberBoostCap,) = stake.boostStakeCap(address(childToken), memberId3);
        require(memberBoostCap > 0, "expected a positive boost cap");
        vm().prank(owner1);
        childToken.approve(address(stake), memberBoostCap);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), memberBoostCap, 1, memberId3, type(uint256).max);

        childToken.transfer(address(pair), 1001);
        parentToken.transfer(address(pair), 1001);
        pair.setReserves(100100e18 + 2002, 100100e18 + 2002);
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId3);
        phase.setPhase(3);

        (uint256 totalSharesBefore,, uint256 withdrawableBefore,, uint256 totalBoostBefore,,,) =
            stake.totalStake(address(childToken));
        require(tinyShares * withdrawableBefore / totalSharesBefore == 0, "expected zero LP payout");
        uint256 balanceBefore = childToken.balanceOf(owner1);
        uint256 lpBefore = pair.balanceOf(address(stake));
        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId3, type(uint256).max);
        require(childToken.balanceOf(owner1) == balanceBefore + memberBoostCap, "boost must be returned");
        require(pair.balanceOf(address(stake)) == lpBefore, "zero payout must not consume LP");
        {
            (uint256 shares, uint256 boost, uint256 waiting, uint256 requested,,,) =
                stake.memberStake(address(childToken), memberId3);
            require(shares == 0 && boost == 0 && waiting == 0 && requested == 0, "position must be cleared");
        }
        (uint256 totalSharesAfter,, uint256 withdrawableAfter,, uint256 totalBoostAfter,,,) =
            stake.totalStake(address(childToken));
        require(totalSharesAfter + tinyShares == totalSharesBefore, "only exiting shares are removed");
        require(withdrawableAfter == withdrawableBefore, "remaining LP must stay in the ledger");
        require(totalBoostAfter + memberBoostCap == totalBoostBefore, "boost liability must be removed");
    }


    function testWithdrawHandsOverLpWhenItCannotBeSplit() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 1);
        (, uint256 shares) = stakeAsOwner(owner1, memberId3, 1001, 1001, 1);
        require(shares > 0, "expected shares");
        (uint256 memberBoostCap,) = stake.boostStakeCap(address(childToken), memberId3);
        require(memberBoostCap > 0, "expected a positive boost cap");
        vm().prank(owner1);
        childToken.approve(address(stake), memberBoostCap);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), memberBoostCap, 1, memberId3, type(uint256).max);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId3);
        phase.setPhase(3);

        (uint256 totalShares,, uint256 withdrawable,,,,,) = stake.totalStake(address(childToken));
        uint256 lpAmount = shares * withdrawable / totalShares;
        require(lpAmount > 0, "expected a positive LP payout");
        require(lpAmount < pair.totalSupply(), "payout must stay below the pair supply");

        // Both reserves are now below `pairSupply / lpAmount`, so `pair.burn` would floor one side
        // to zero and revert. The withdrawal has to hand the LP over unburned instead of reverting.
        pair.setReserves(1, 1);

        uint256 tokenBefore = childToken.balanceOf(owner1);
        uint256 parentBefore = parentToken.balanceOf(owner1);
        uint256 lpStakeBefore = pair.balanceOf(address(stake));
        uint256 lpUserBefore = pair.balanceOf(owner1);
        vm().recordLogs();
        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId3, type(uint256).max);

        require(childToken.balanceOf(owner1) == tokenBefore + memberBoostCap, "boost must be returned");
        require(parentToken.balanceOf(owner1) == parentBefore, "no parent payout");
        require(pair.balanceOf(owner1) == lpUserBefore + lpAmount, "LP must be handed to the withdrawer");
        require(pair.balanceOf(address(stake)) == lpStakeBefore - lpAmount, "contract LP must match the ledger");

        // The same branch seen from the event: nothing burned, the whole converted LP handed over.
        {
            Vm.Log[] memory logs = vm().getRecordedLogs();
            bytes32 topic = keccak256(
                "StakeWithdrawn(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"
            );
            bool found;
            for (uint256 i; i < logs.length; ++i) {
                if (logs[i].emitter != address(stake) || logs[i].topics.length == 0) continue;
                if (logs[i].topics[0] != topic) continue;
                require(logs[i].topics[3] == bytes32(memberId3), "event member");
                (uint256 withdrawableLpBurned, uint256 withdrawableLpToMember) = _withdrawnLp(logs[i].data);
                require(withdrawableLpBurned == 0, "the handover branch burns nothing");
                require(withdrawableLpToMember == lpAmount, "the whole converted LP goes to the member");
                found = true;
            }
            require(found, "missing StakeWithdrawn");
        }
        (uint256 sharedAfter, uint256 boostAfter, uint256 waitingAfter, uint256 requestedAfter,,,) =
            stake.memberStake(address(childToken), memberId3);
        require(
            sharedAfter == 0 && boostAfter == 0 && waitingAfter == 0 && requestedAfter == 0, "position cleared"
        );
        (uint256 sharesLeft,,,,,,) = stake.memberStake(address(childToken), memberId1);
        require(sharesLeft == 1000e18, "other position untouched");

        // The handed-over LP is a live claim: once the pair can be split again the withdrawer exits it directly.
        pair.setReserves(1000e18, 1000e18);
        vm().prank(owner1);
        pair.transfer(address(pair), lpAmount);
        vm().prank(owner1);
        (uint256 burned0, uint256 burned1) = pair.burn(owner1);
        require(burned0 > 0 && burned1 > 0, "LP must be redeemable after recovery");
        require(childToken.balanceOf(owner1) > tokenBefore + memberBoostCap, "redeemed child tokens");
    }

    function testWithdrawUsesPoolStateAfterFeeSettlement() external {
        address tokenAddress = address(childToken);
        stakeAsOwner(owner1, memberId1, 50_000e18, 50_000e18, 1);
        (, uint256 shares) = stakeAsOwner(owner1, memberId3, 6, 6, 1);

        // The mock swap sets the child reserve to one unit per LP and grows the fee balance.
        uint256 pairSupply = pair.totalSupply();
        parentToken.transfer(address(pair), 350_000e18);
        pair.swap(childToken.balanceOf(address(pair)) - pairSupply, 0, address(this), "");
        (uint256 totalShares,, uint256 withdrawableLp,,,,,) = stake.totalStake(tokenAddress);
        require(shares * withdrawableLp / totalShares == 1, "expected one LP for withdrawal");

        vm().prank(owner1);
        stake.unstake(tokenAddress, memberId3);
        phase.setPhase(3);

        uint256 lpBalanceBefore = pair.balanceOf(owner1);
        vm().prank(owner1);
        stake.withdraw(tokenAddress, memberId3, type(uint256).max);

        require(stake.totalBurnedToken(tokenAddress) > 0, "fees must settle during withdrawal");
        require(childToken.balanceOf(address(pair)) < pair.totalSupply(), "one LP is too small to burn after settlement");
        require(pair.balanceOf(owner1) == lpBalanceBefore + 1, "withdrawal must hand over the LP");
    }

    function testCanWithdrawMatchesWithdrawBehavior() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Before unstake
        require(!stake.canWithdraw(address(childToken), memberId1), "Should not be withdrawable before unstake");

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        // At phase 1 (unstake phase)
        require(!stake.canWithdraw(address(childToken), memberId1), "Should not be withdrawable at unstake phase");

        // At phase 11 (exact boundary)
        phase.setPhase(11);
        require(!stake.canWithdraw(address(childToken), memberId1), "Should not be withdrawable at exact boundary");

        // At phase 12 (after boundary)
        phase.setPhase(12);
        require(stake.canWithdraw(address(childToken), memberId1), "Should be withdrawable after boundary");
    }

    function testCanWithdrawReturnsFalse() external {
        require(!stake.canWithdraw(address(childToken), memberId1), "Should not be withdrawable initially");

        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        require(!stake.canWithdraw(address(childToken), memberId1), "Should not be withdrawable before unstake");

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);
        require(!stake.canWithdraw(address(childToken), memberId1), "Should not be withdrawable immediately");

        phase.setPhase(11);
        require(!stake.canWithdraw(address(childToken), memberId1), "Should not be withdrawable at phase 11");

        phase.setPhase(12);
        require(stake.canWithdraw(address(childToken), memberId1), "Should be withdrawable at phase 12");
    }

    // ============ Merge Tests ============

    function testMergeWaitResetsOnlyAfterReceivingMoreThanExistingShares() external {
        vm().prank(address(pair));
        childToken.burn(100000e18);
        vm().prank(address(pair));
        parentToken.burn(100000e18);
        pair.setReserves(0, 0);
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        require(stake.lastMajorStakeRound(address(childToken), memberId1) == 1, "first stake starts the wait");
        phase.setPhase(2);
        stakeAsOwner(owner1, memberId1, 100e18, 100e18, 10);
        require(stake.lastMajorStakeRound(address(childToken), memberId1) == 1, "small top-up keeps the wait");
        phase.setPhase(3);
        stakeAsOwner(owner1, memberId1, 2000e18, 2000e18, 10);
        require(stake.lastMajorStakeRound(address(childToken), memberId1) == 3, "large liquidity top-up resets");
        vm().prank(owner1);
        childToken.approve(address(stake), 100e18);
        phase.setPhase(4);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 10e18, 10, memberId1, type(uint256).max);
        phase.setPhase(5);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 10e18, 10, memberId1, type(uint256).max);
        require(stake.lastMajorStakeRound(address(childToken), memberId1) == 4, "equal boost does not reset");
        phase.setPhase(6);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 21e18, 10, memberId1, type(uint256).max);
        require(stake.lastMajorStakeRound(address(childToken), memberId1) == 6, "large boost resets");
        phase.setPhase(16);
        vm().prank(owner1);
        vm().expectRevert(abi.encodeWithSelector(IStakeErrors.MergeWaitingPeriodNotElapsed.selector, 16, 16));
        stake.mergeStake(address(childToken), memberId1, memberId2);
        phase.setPhase(17);
        vm().prank(owner1);
        stake.mergeStake(address(childToken), memberId1, memberId2);
        require(stake.lastMajorStakeRound(address(childToken), memberId1) == 0, "source cleared");
        require(stake.lastMajorStakeRound(address(childToken), memberId2) == 17, "empty receiver starts a new wait");
        vm().prank(owner2);
        vm().expectRevert(abi.encodeWithSelector(IStakeErrors.MergeWaitingPeriodNotElapsed.selector, 17, 27));
        stake.mergeStake(address(childToken), memberId2, memberId3);
    }

    function testMergeStakeBasic() external {
        // Stake in source
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        (uint256 sourceShares, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        require(sourceShares > 0, "Source should have shares");

        // Merge to empty target
        phase.setPhase(20);
        vm().prank(owner1);
        stake.mergeStake(address(childToken), memberId1, memberId3);

        (uint256 sourceSharesAfter, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        (uint256 targetShares, , uint256 targetPhases, , , ,) = stake.memberStake(address(childToken), memberId3);

        require(sourceSharesAfter == 0, "Source should be cleared");
        require(targetShares == sourceShares, "Target should receive all shares");
        require(targetPhases == 10, "Target should inherit promised phases");
    }

    function testMergeStakeRejectsMissingTargetMember() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        (uint256 sourceSharesBefore, , , , , ,) = stake.memberStake(address(childToken), memberId1);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.mergeStake.selector, address(childToken), memberId1, 999999),
            abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, uint256(999999)),
            "Should reject a missing target member"
        );

        (uint256 sourceSharesAfter, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        (uint256 missingTargetShares, , , , , ,) = stake.memberStake(address(childToken), 999999);
        require(sourceSharesAfter == sourceSharesBefore, "Source stake must remain intact");
        require(missingTargetShares == 0, "Missing target must not receive stake");
    }

    function testMergeStakeRevertsIfSourceVoted() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Simulate vote
        vote.setVoteAmount(address(childToken), 1, memberId1, 100);

        vm().prank(owner1);
        vm().expectRevert(
            abi.encodeWithSelector(IStakeErrors.GovPowerUsed.selector, address(childToken), 1, memberId1)
        );
        stake.mergeStake(address(childToken), memberId1, memberId3);
    }

    function testMergeStakeRevertsIfTargetPhasesTooShort() external {
        // Stake in source with 10 phases
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Stake in target with 5 phases
        stakeAsOwner(owner1, memberId3, 500e18, 500e18, 5);

        // Try to merge (should fail because target phases < source phases)
        phase.setPhase(20);
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.mergeStake.selector, address(childToken), memberId1, memberId3),
            abi.encodeWithSelector(IStakeErrors.TargetPromisedWaitingPhasesTooShort.selector, 5, 10),
            "Should revert when target phases are shorter"
        );
    }

    function testMergeStakeSucceedsWhenTargetPhasesLonger() external {
        // Stake in source with 5 phases
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 5);

        (uint256 sourceShares, , , , , ,) = stake.memberStake(address(childToken), memberId1);

        // Stake in target with 10 phases
        stakeAsOwner(owner1, memberId3, 500e18, 500e18, 10);

        (uint256 targetSharesBefore, , , , , ,) = stake.memberStake(address(childToken), memberId3);
        uint256 govPowerAddedBefore = stake.totalGovPowerAdded(address(childToken), 1);

        // Merge should succeed
        phase.setPhase(20);
        vm().prank(owner1);
        stake.mergeStake(address(childToken), memberId1, memberId3);

        (uint256 sourceSharesAfter, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        (uint256 targetSharesAfter, , uint256 targetPhases, , , ,) = stake.memberStake(address(childToken), memberId3);

        require(sourceSharesAfter == 0, "Source should be cleared");
        require(targetSharesAfter == targetSharesBefore + sourceShares, "Target should accumulate shares");
        require(targetPhases == 10, "Target should keep its phases");
        require(
            stake.totalGovPowerRemoved(address(childToken), 20) == sourceShares * 5,
            "the source removal uses the source waiting period"
        );
        require(
            stake.totalGovPowerAdded(address(childToken), 20) == govPowerAddedBefore + sourceShares * targetPhases,
            "the target addition uses the target waiting period"
        );
        require(stake.lastMajorStakeRound(address(childToken), memberId3) == 20, "major received liquidity resets the wait");
    }


    // ============ Fee Settlement Tests ============

    function testSettleFeesReclassifiesLP() external {
        // Stake to create withdrawable LP
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Simulate trading fees by increasing reserves
        childToken.transfer(address(pair), 50e18);
        parentToken.transfer(address(pair), 50e18);
        pair.setReserves(101050e18, 101050e18);

        // Settle fees (reclassification happens)
        vm().prank(owner1);
        stake.settleFees(address(childToken));

        // Check that fees were classified
        (, uint256 totalLp, uint256 withdrawableLp, uint256 feeLp, , , ,) =
            stake.totalStake(address(childToken));

        require(withdrawableLp > 0, "Withdrawable LP should exist");
        require(feeLp > 0, "Fee LP should be classified");
        require(totalLp == withdrawableLp + feeLp, "Total should equal sum");
    }

    function testSettleFeesMultipleTimes() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Simulate fees
        childToken.transfer(address(pair), 10e18);
        parentToken.transfer(address(pair), 10e18);
        pair.setReserves(101010e18, 101010e18);

        // First settlement
        vm().prank(owner1);
        stake.settleFees(address(childToken));

        // Second settlement in same phase should not revert
        vm().prank(owner1);
        stake.settleFees(address(childToken));

        // Move to next phase and settle again
        phase.setPhase(2);

        vm().prank(owner1);
        stake.settleFees(address(childToken));

        // Should complete without reverting
        require(true, "Should handle multiple settlements");
    }

    // ============ Share Calculation Tests ============

    function testSharesCalculationFirstDeposit() external {
        // First deposit should get shares equal to LP minted
        (uint256 govPower, uint256 shares) = stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        require(shares > 0, "Should mint shares");
        require(govPower == shares * 10, "Governance power should be shares * phases");

        (, , uint256 withdrawableLp, , , , ,) = stake.totalStake(address(childToken));
        require(withdrawableLp > 0, "Should have withdrawable LP");
    }

    function testSharesCalculationSecondDeposit() external {
        // First deposit
        (, uint256 shares1) = stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Second deposit by different user with same amount
        (, uint256 shares2) = stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        // Both deposits should get non-zero shares
        require(shares1 > 0, "First deposit should get shares");
        require(shares2 > 0, "Second deposit should get shares");

        // The exact ratio depends on LP mechanics, just verify both are reasonable
        // First deposit typically gets more due to being first liquidity provider
        require(shares2 < shares1 * 2, "Second deposit shares should be in reasonable range");
    }

    // ============ Proportional-Conversion Tests ============
    // There is no slippage parameter any more: the contract deposits as much as the reserves allow and
    // the remainder is never transferred, so it stays in the caller's wallet.

    function testConversionRemainderStaysWithCaller() external {
        // A deposit that matches the pool ratio as-is, so the measured call has to trim one side.
        childToken.transfer(address(pair), 100000e18);
        pair.setReserves(200000e18, 100000e18);
        stakeAsOwner(owner1, memberId1, 2000e18, 1000e18, 10);

        // The first stake moved the reserves, so the expectation is derived from them, not assumed.
        (uint112 reserve0, uint112 reserve1, ) = pair.getReserves();
        (uint256 reserveToken, uint256 reserveParent) = address(childToken) == pair.token0()
            ? (uint256(reserve0), uint256(reserve1))
            : (uint256(reserve1), uint256(reserve0));

        uint256 tokenDesired = 2000e18;
        uint256 parentDesired = (tokenDesired * reserveParent) / reserveToken + 1e18; // deliberately surplus
        uint256 expectedParent = (tokenDesired * reserveParent) / reserveToken;
        require(expectedParent < parentDesired, "sanity: the parent side must be the one that gets trimmed");

        uint256 tokenBefore = childToken.balanceOf(owner2);
        uint256 parentBefore = parentToken.balanceOf(owner2);
        vm().recordLogs();
        (, uint256 shares) = stakeAsOwner(owner2, memberId2, tokenDesired, parentDesired, 10);
        require(shares > 0, "the stake must still succeed");

        (uint256 tokenAmount, uint256 parentTokenAmount,,) = _eventAmountsOfLastLiquidityStaked();
        require(tokenAmount == tokenDesired, "the token side is kept whole");
        require(parentTokenAmount == expectedParent, "the parent side is trimmed to the reserve ratio");

        require(
            tokenBefore - childToken.balanceOf(owner2) == tokenAmount,
            "only the deposited token amount left the caller"
        );
        require(
            parentBefore - parentToken.balanceOf(owner2) == parentTokenAmount,
            "the trimmed parent remainder stayed with the caller"
        );
    }

    function testConversionOnTokenSideLeavesRemainderWithCaller() external {
        // The mirror case: the parent side is whole and the token side is the trimmed one.
        childToken.transfer(address(pair), 100000e18);
        pair.setReserves(200000e18, 100000e18);
        stakeAsOwner(owner1, memberId1, 2000e18, 1000e18, 10);

        (uint112 reserve0, uint112 reserve1, ) = pair.getReserves();
        (uint256 reserveToken, uint256 reserveParent) = address(childToken) == pair.token0()
            ? (uint256(reserve0), uint256(reserve1))
            : (uint256(reserve1), uint256(reserve0));

        uint256 parentDesired = 2000e18;
        uint256 expectedToken = (parentDesired * reserveToken) / reserveParent;
        uint256 tokenDesired = expectedToken + 1e18; // surplus token side, so it gets trimmed

        uint256 tokenBefore = childToken.balanceOf(owner2);
        uint256 parentBefore = parentToken.balanceOf(owner2);
        vm().recordLogs();
        stakeAsOwner(owner2, memberId2, tokenDesired, parentDesired, 10);

        (uint256 tokenAmount, uint256 parentTokenAmount,,) = _eventAmountsOfLastLiquidityStaked();
        require(parentTokenAmount == parentDesired, "the parent side is kept whole");
        require(tokenAmount == expectedToken, "the token side is trimmed to the reserve ratio");
        require(tokenAmount < tokenDesired, "sanity: the surplus really was trimmed");

        require(
            tokenBefore - childToken.balanceOf(owner2) == tokenAmount,
            "the trimmed token remainder stayed with the caller"
        );
        require(
            parentBefore - parentToken.balanceOf(owner2) == parentTokenAmount,
            "only the deposited parent amount left the caller"
        );
    }

    function testConversionDoesNotRevertOnLargeImbalance() external {
        // Previously a wild imbalance tripped `SlippageExceeded`; now it just deposits less.
        childToken.transfer(address(pair), 100000e18);
        pair.setReserves(200000e18, 100000e18);
        stakeAsOwner(owner1, memberId1, 2000e18, 1000e18, 10);

        (uint112 reserve0, uint112 reserve1, ) = pair.getReserves();
        (uint256 reserveToken, uint256 reserveParent) = address(childToken) == pair.token0()
            ? (uint256(reserve0), uint256(reserve1))
            : (uint256(reserve1), uint256(reserve0));
        uint256 parentDesired = 900e18;
        uint256 expectedToken = (parentDesired * reserveToken) / reserveParent;

        vm().recordLogs();
        (, uint256 shares) = stakeAsOwner(owner2, memberId2, 2000e18, parentDesired, 10);
        require(shares > 0, "an imbalanced stake is accepted");

        (uint256 tokenAmount, uint256 parentTokenAmount,,) = _eventAmountsOfLastLiquidityStaked();
        require(parentTokenAmount == parentDesired, "the parent side is kept whole");
        require(tokenAmount == expectedToken, "the token side converges to the reserve ratio");
        require(tokenAmount < 2000e18, "the surplus token side was trimmed instead of reverting");
    }

    /// @dev Reads the last `LiquidityStaked` amount pair out of the recorded logs.
    function _eventAmountsOfLastLiquidityStaked()
        internal
        returns (
            uint256 tokenAmount,
            uint256 parentTokenAmount,
            uint256 promisedWaitingPhases,
            uint256 prevPromisedWaitingPhases
        )
    {
        Vm.Log[] memory logs = vm().getRecordedLogs();
        bytes32 topic = keccak256(
            "LiquidityStaked(address,uint256,uint256,address,address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"
        );
        for (uint256 i = logs.length; i > 0; --i) {
            if (logs[i - 1].emitter != address(stake) || logs[i - 1].topics.length == 0) continue;
            if (logs[i - 1].topics[0] != topic) continue;
            LiquidityStakedEventData memory eventData = _decodeLiquidityStaked(logs[i - 1].data);
            return (
                eventData.tokenAmount,
                eventData.parentTokenAmount,
                eventData.promisedWaitingPhases,
                eventData.prevPromisedWaitingPhases
            );
        }
        revert("missing LiquidityStaked");
    }

    // ============ Unpermissioned Increase ============

    /// @notice A third party can add liquidity to someone else's `memberId`; the shares go to the target.
    function testNonOwnerCanStakeLiquidityForMember() external {
        vm().recordLogs();
        (, uint256 shares) = stakeAsOwner(owner2, memberId1, 1000e18, 1000e18, 10);
        require(shares > 0, "the third-party stake must succeed");

        (uint256 targetShares, , uint256 targetPhases, , , ,) = stake.memberStake(address(childToken), memberId1);
        require(targetShares == shares, "the shares belong to the target memberId");
        require(targetPhases == 10, "an empty position takes the caller's waiting period");

        (uint256 otherShares, , , , , ,) = stake.memberStake(address(childToken), memberId2);
        require(otherShares == 0, "the caller's own memberId is untouched");
        require(stake.govPower(address(childToken), 1, memberId1) == shares * 10, "the governance power belong to the target");

        Vm.Log[] memory logs = vm().getRecordedLogs();
        bytes32 topic = keccak256(
            "LiquidityStaked(address,uint256,uint256,address,address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"
        );
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(stake) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != topic) continue;
            LiquidityStakedEventData memory eventData = _decodeLiquidityStaked(logs[i].data);
            require(eventData.caller == owner2, "caller is the third party");
            require(eventData.memberOwner == owner1, "memberOwner is the NFT holder");
            require(eventData.caller != eventData.memberOwner, "the two roles must be tellable apart");
            found = true;
        }
        require(found, "missing LiquidityStaked");
    }

    /// @notice A third party can also add boost, and the same role split is visible in the payload.
    function testNonOwnerCanStakeBoostForMember() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        vm().prank(owner2);
        childToken.approve(address(stake), 100e18);

        vm().recordLogs();
        vm().prank(owner2);
        stake.stakeBoost(address(childToken), 100e18, 10, memberId1, type(uint256).max);

        (, uint256 targetBoost, , , , ,) = stake.memberStake(address(childToken), memberId1);
        require(targetBoost == 100e18, "the boost belongs to the target memberId");

        Vm.Log[] memory logs = vm().getRecordedLogs();
        bytes32 topic = keccak256(
            "BoostStaked(address,uint256,uint256,address,address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"
        );
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(stake) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != topic) continue;
            BoostStakedEventData memory eventData = _decodeBoostStaked(logs[i].data);
            require(eventData.caller == owner2, "caller is the third party");
            require(eventData.memberOwner == owner1, "memberOwner is the NFT holder");
            require(eventData.caller != eventData.memberOwner, "the two roles must be tellable apart");
            require(eventData.boostAmount == 100e18, "event boost amount");
            found = true;
        }
        require(found, "missing BoostStaked");
    }

    /// @notice A non-holder cannot raise the waiting period of a non-empty position.
    function testNonOwnerCannotRaisePhasesOnExistingPosition() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 5);

        vm().prank(owner2);
        childToken.approve(address(stake), 1000e18);
        vm().prank(owner2);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner2);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(childToken), 1000e18, 1000e18, 10, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(
                IStakeErrors.PromisedWaitingPhasesRewritten.selector, address(childToken), memberId1, 10, 5
            ),
            "Should revert when a non-holder raises the waiting period"
        );

        // The same call with the current value goes through.
        vm().prank(owner2);
        (, uint256 shares) = stake.stakeLiquidity(address(childToken), 1000e18, 1000e18, 5, memberId1, type(uint256).max);
        require(shares > 0, "reusing the current waiting period must succeed");
        (, , uint256 phasesAfter, , , ,) = stake.memberStake(address(childToken), memberId1);
        require(phasesAfter == 5, "the waiting period is unchanged");
    }

    /// @notice Everybody, holder included, is barred from lowering the waiting period.
    function testWaitingPhasesCannotBeLowered() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        childToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(childToken), 1000e18, 1000e18, 5, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.PromisedWaitingPhasesDecreased.selector, 5, 10),
            "The holder cannot lower the waiting period either"
        );

        // The holder may still raise it.
        vm().prank(owner1);
        stake.stakeLiquidity(address(childToken), 1000e18, 1000e18, 12, memberId1, type(uint256).max);
        (, , uint256 phasesAfter, , , ,) = stake.memberStake(address(childToken), memberId1);
        require(phasesAfter == 12, "the holder can raise the waiting period");
    }

    /// @notice A non-holder may pick any waiting period, including `MAX`, on an empty position.
    function testNonOwnerCanPickAnyPhasesOnEmptyPosition() external {
        (, uint256 shares) = stakeAsOwner(owner2, memberId1, 1000e18, 1000e18, PROMISED_WAITING_PHASES_MAX);
        require(shares > 0, "an empty position takes the caller's waiting period");
        (, , uint256 phases, , , ,) = stake.memberStake(address(childToken), memberId1);
        require(phases == PROMISED_WAITING_PHASES_MAX, "the empty position takes MAX");
    }

    /// @notice A non-holder is barred from touching the period at all, in either direction, and always
    ///         gets the "rewritten" error: the permission question is answered before the direction one.
    function testNonOwnerCannotLowerPhasesOnExistingPosition() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner2);
        childToken.approve(address(stake), 1000e18);
        vm().prank(owner2);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner2);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(childToken), 1000e18, 1000e18, 5, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(
                IStakeErrors.PromisedWaitingPhasesRewritten.selector, address(childToken), memberId1, 5, 10
            ),
            "A non-holder lowering the period is told it may not rewrite, not that it decreased"
        );
    }

    /// @notice The same rule applies to `stakeBoost`, which is the other entry that moves the period.
    function testNonOwnerCannotRewriteBoostPhasesOnExistingPosition() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner2);
        childToken.approve(address(stake), 100e18);

        vm().prank(owner2);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.stakeBoost.selector, address(childToken), 100e18, 12, memberId1, type(uint256).max),
            abi.encodeWithSelector(
                IStakeErrors.PromisedWaitingPhasesRewritten.selector, address(childToken), memberId1, 12, 10
            ),
            "A non-holder cannot raise the period through stakeBoost either"
        );

        // Lowering is the same permission question for a non-holder, so it gets the same error.
        vm().prank(owner2);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.stakeBoost.selector, address(childToken), 100e18, 9, memberId1, type(uint256).max),
            abi.encodeWithSelector(
                IStakeErrors.PromisedWaitingPhasesRewritten.selector, address(childToken), memberId1, 9, 10
            ),
            "A non-holder lowering through stakeBoost is told it may not rewrite"
        );

        // Reusing the current value is still allowed.
        vm().prank(owner2);
        stake.stakeBoost(address(childToken), 100e18, 10, memberId1, type(uint256).max);
        (, , uint256 phasesAfter, , , ,) = stake.memberStake(address(childToken), memberId1);
        require(phasesAfter == 10, "the period is unchanged");
    }

    /// @notice The branch reads `promisedWaitingPhases`, not the share balances: a record the contract
    ///         has never written has a zero period and nothing to protect, so any caller may set it.
    ///         `MIN > 0` (enforced at deploy time) is what makes "zero" mean "never written".
    function testZeroPeriodMarksAnUntouchedRecord() external {
        (uint256 sharesBefore, uint256 boostBefore, uint256 phasesBefore,, , , ) =
            stake.memberStake(address(childToken), memberId1);
        require(sharesBefore == 0 && boostBefore == 0 && phasesBefore == 0, "fresh record is all-zero");

        // A third party sets the period on that untouched record; nothing is rewritten.
        (uint256 govPowerAdded, uint256 shares) = stakeAsOwner(owner2, memberId1, 1000e18, 1000e18, 7);
        require(shares > 0 && govPowerAdded > 0, "the untouched record accepts the caller's period");
        (, , uint256 phasesAfter, , , ,) = stake.memberStake(address(childToken), memberId1);
        require(phasesAfter == 7, "the period is the one the caller picked");

        // Once the period is non-zero the record is closed to third-party rewrites.
        vm().prank(owner2);
        childToken.approve(address(stake), 100e18);
        vm().prank(owner2);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.stakeBoost.selector, address(childToken), 100e18, 8, memberId1, type(uint256).max),
            abi.encodeWithSelector(
                IStakeErrors.PromisedWaitingPhasesRewritten.selector, address(childToken), memberId1, 8, 7
            ),
            "a non-zero period makes the record closed"
        );
    }

    /// @notice A non-existent `memberId` reverts with the MemberNFT standard error, not `NotMemberOwner`.
    function testStakeRevertsWithNonexistentMemberId() external {
        uint256 missingMemberId = 999;

        vm().prank(owner1);
        childToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(childToken), 1000e18, 1000e18, 10, missingMemberId
            , type(uint256).max),
            abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, missingMemberId),
            "unknown memberId falls through to the ERC721 error"
        );

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.stakeBoost.selector, address(childToken), 100e18, 10, missingMemberId, type(uint256).max),
            abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, missingMemberId),
            "stakeBoost uses the same existence check"
        );
    }

    /// @notice `prevPromisedWaitingPhases` separates a first stake from an increase.
    function testPrevPromisedWaitingPhasesDistinguishesFirstStakeFromIncrease() external {
        // First stake: no previous value, so the payload carries a zero old value against a non-zero new one.
        vm().recordLogs();
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 5);
        (, uint256 parentAmount, uint256 newPhases, uint256 prevPhases) = _eventAmountsOfLastLiquidityStaked();
        require(parentAmount > 0, "sanity: the first stake deposited something");
        require(prevPhases == 0, "a first stake has no previous waiting period");
        require(newPhases == 5, "the new value is the requested one");
        require(prevPhases != newPhases, "the two fields must be tellable apart");

        // Increasing stake: both sides are non-zero and differ by the raise.
        vm().recordLogs();
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 9);
        (,, newPhases, prevPhases) = _eventAmountsOfLastLiquidityStaked();
        require(prevPhases == 5, "the old value is the one written before the call");
        require(newPhases == 9, "the new value is the raised one");
        require(prevPhases != newPhases, "the two fields must be tellable apart");
    }

    /// @notice `BoostStaked` carries the same old/new pair when only the waiting period moves.
    function testBoostPrevPromisedWaitingPhasesDistinguishesFirstStakeFromIncrease() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 5);
        vm().prank(owner1);
        childToken.approve(address(stake), 1000e18);

        vm().recordLogs();
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 10e18, 7, memberId1, type(uint256).max);
        (uint256 prevPhases, uint256 newPhases, uint256 powerAdded) = _lastBoostPhases();
        require(prevPhases == 5, "the old value is the one written before the call");
        require(newPhases == 7, "the new value is the raised one");
        require(prevPhases != newPhases, "the two fields must be tellable apart");
        require(powerAdded > 0, "raising the period adds governance power");

        // A boost that keeps the waiting period reports the same value on both sides.
        vm().recordLogs();
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 10e18, 7, memberId1, type(uint256).max);
        (prevPhases, newPhases, powerAdded) = _lastBoostPhases();
        require(prevPhases == 7 && newPhases == 7, "an unchanged period reports equal values");
        require(powerAdded == 0, "no governance power are added when the period does not move");
    }

    function _lastBoostPhases() internal returns (uint256 prevPhases, uint256 newPhases, uint256 powerAdded) {
        Vm.Log[] memory logs = vm().getRecordedLogs();
        bytes32 topic = keccak256(
            "BoostStaked(address,uint256,uint256,address,address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"
        );
        for (uint256 i = logs.length; i > 0; --i) {
            if (logs[i - 1].emitter != address(stake) || logs[i - 1].topics.length == 0) continue;
            if (logs[i - 1].topics[0] != topic) continue;
            BoostStakedEventData memory eventData = _decodeBoostStaked(logs[i - 1].data);
            return (eventData.prevPromisedWaitingPhases, eventData.promisedWaitingPhases, eventData.govPowerAdded);
        }
        revert("missing BoostStaked");
    }

    // ============ Edge Cases ============


    function testBoostHistoryTracking() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        uint256 boostBefore = stake.validBoostShares(address(childToken), 1, memberId1);
        require(boostBefore == 0, "Should have no boost initially");

        // Add boost
        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 500e18, 10, memberId1, type(uint256).max);

        uint256 boostAfter = stake.validBoostShares(address(childToken), 1, memberId1);
        require(boostAfter == 500e18, "Should track boost shares");
        require(
            stake.totalValidBoostShares(address(childToken), 1) == boostAfter,
            "the only booster's valid shares are the community total"
        );

    }

    function testGovPowerLedgerSplitsIntoAddedAndRemoved() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        uint256 afterStake = _totalGovPower(address(childToken));

        // Raising the waiting phases raises the same member's governance power, so the community total grows.
        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 500e18, 12, memberId1, type(uint256).max);
        uint256 memberGovPower = _govPower(address(childToken), memberId1);
        require(memberGovPower > afterStake, "the boost raises the member's governance power");

        // A second member keeps the community total from dropping to zero on the unlock below.
        stakeAsOwner(owner2, memberId2, 400e18, 400e18, 10);
        uint256 peak = _totalGovPower(address(childToken));
        require(peak > memberGovPower, "two members hold more than one");

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        uint256 round = phase.currentPhase();
        require(stake.totalGovPowerAdded(address(childToken), round) == peak, "added equals the peak");
        require(
            stake.totalGovPowerRemoved(address(childToken), round) == memberGovPower,
            "removed equals what the unlocked member held"
        );
        require(
            _totalGovPower(address(childToken)) == peak - memberGovPower,
            "total is added minus removed"
        );
        require(_govPower(address(childToken), memberId1) == 0, "the unlocked member holds no governance power");
        require(
            _govPower(address(childToken), memberId2) == peak - memberGovPower,
            "the remaining member holds the rest"
        );
    }

    function testValidBoostSharesLedgerSplitsIntoAddedAndRemoved() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        vm().prank(owner1);
        childToken.approve(address(stake), 100e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 100e18, 10, memberId1, type(uint256).max);

        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);
        vm().prank(owner2);
        childToken.approve(address(stake), 100e18);
        vm().prank(owner2);
        stake.stakeBoost(address(childToken), 100e18, 10, memberId2, type(uint256).max);

        uint256 round = phase.currentPhase();
        require(stake.totalValidBoostSharesAdded(address(childToken), round) == 200e18, "added is the sum");
        require(stake.totalValidBoostSharesRemoved(address(childToken), round) == 0, "nothing removed yet");

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);
        require(stake.totalValidBoostSharesRemoved(address(childToken), round) == 100e18, "removed is the unlock");
        require(stake.totalValidBoostShares(address(childToken), round) == 100e18, "total is added minus removed");
        require(stake.validBoostShares(address(childToken), round, memberId1) == 0, "the unlocked member is out");
        require(stake.validBoostShares(address(childToken), round, memberId2) == 100e18, "the other keeps its own");
    }

    function testGovPowerHistoryKeepsPastRounds() external {
        (, uint256 shares) = stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        uint256 roundOneGovPower = shares * 10;

        phase.setPhase(2);
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        require(
            stake.govPower(address(childToken), 1, memberId1) == roundOneGovPower,
            "round 1 keeps the weight the member had"
        );
        require(stake.govPower(address(childToken), 2, memberId1) == 0, "round 2 records the unlock");
        require(stake.totalGovPower(address(childToken), 1) == roundOneGovPower, "round 1 total is frozen");
        require(stake.totalGovPower(address(childToken), 2) == 0, "round 2 total follows the unlock");
        require(
            stake.totalGovPowerRemoved(address(childToken), 2) == roundOneGovPower,
            "the removal is recorded in round 2"
        );
        require(
            stake.totalGovPowerAdded(address(childToken), 1)
                == stake.totalGovPowerAdded(address(childToken), 2),
            "round 2 adds nothing"
        );
        require(stake.totalGovPowerRemoved(address(childToken), 1) == 0, "round 1 removes nothing");
    }

    function testRoundGatedGettersRevertForFutureRound() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 500e18, 10, memberId1, type(uint256).max);

        // Every point-in-time read is gated the same way, so no getter can report the latest record as
        // if it belonged to a round that has not started.
        bytes4[2] memory memberScoped = [stake.govPower.selector, stake.validBoostShares.selector];
        for (uint256 i; i < memberScoped.length; ++i) {
            _expectRevertData(
                address(stake),
                abi.encodeWithSelector(memberScoped[i], address(childToken), 999, memberId1),
                abi.encodeWithSelector(IStakeErrors.RoundNotStarted.selector, 999, 1),
                "the member ledger rejects a future round"
            );
        }

        bytes4[6] memory communityScoped = [
            stake.totalGovPower.selector,
            stake.totalGovPowerAdded.selector,
            stake.totalGovPowerRemoved.selector,
            stake.totalValidBoostShares.selector,
            stake.totalValidBoostSharesAdded.selector,
            stake.totalValidBoostSharesRemoved.selector
        ];
        for (uint256 i; i < communityScoped.length; ++i) {
            _expectRevertData(
                address(stake),
                abi.encodeWithSelector(communityScoped[i], address(childToken), 999),
                abi.encodeWithSelector(IStakeErrors.RoundNotStarted.selector, 999, 1),
                "the community ledger rejects the same future round"
            );
        }
    }

    function testTotalStakeReturnsZeroForUnregisteredToken() external view {
        address fakeToken = address(0xdead);
        (uint256 totalShares, uint256 totalLp, uint256 withdrawableLp, uint256 feeLp, , , ,) =
            stake.totalStake(fakeToken);

        require(totalShares == 0, "Should return zero total shares");
        require(totalLp == 0, "Should return zero total LP");
        require(withdrawableLp == 0, "Should return zero withdrawable LP");
        require(feeLp == 0, "Should return zero fee LP");
    }

    function testWithdrawClearsAllState() external {
        // Stake with boost
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 500e18, 10, memberId1, type(uint256).max);

        (uint256 sharesBefore, uint256 boostBefore, , , , ,) =
            stake.memberStake(address(childToken), memberId1);
        require(sharesBefore > 0, "Should have shares");
        require(boostBefore > 0, "Should have boost");

        // Unstake and withdraw
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        phase.setPhase(12);

        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId1, type(uint256).max);

        (uint256 sharesAfter, uint256 boostAfter, uint256 phases, uint256 unlock, , ,) =
            stake.memberStake(address(childToken), memberId1);

        require(sharesAfter == 0, "Shares should be cleared");
        require(boostAfter == 0, "Boost should be cleared");
        require(phases == 0, "Phases should be cleared");
        require(unlock == 0, "Unlock should be cleared");
    }

    // Test basic scenario
    function testFullStakingCycle() external {
        // Stake
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Verify stake
        (uint256 shares, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        require(shares > 0, "Should have shares");

        // Unstake
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        // Advance phases
        phase.setPhase(12);

        // Withdraw
        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId1, type(uint256).max);

        // Verify cleared
        (shares, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        require(shares == 0, "Shares should be cleared");
    }

    // ============ Pair Caching Tests ============

    function testPairReadAndCache() external {
        // First stake should read from factory and cache
        address pairBefore = stake.pairAddress(address(childToken));
        require(pairBefore == address(0), "Pair should not be cached yet");

        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        address pairAfter = stake.pairAddress(address(childToken));
        require(pairAfter == address(pair), "Pair should be cached");

        // Second stake should use cached pair (no factory access)
        stakeAsOwner(owner2, memberId2, 500e18, 500e18, 10);

        address pairStillCached = stake.pairAddress(address(childToken));
        require(pairStillCached == address(pair), "Pair should remain cached");
    }


    function testUnregisteredTokenRevertsAllEntries() external {
        // Create a token without pair
        LOVE20Token orphanToken = new LOVE20Token(
            "Orphan Token",
            "ORPHAN",
            1000000e18,
            2000000e18,
            address(this),
            address(this),
            address(parentToken)
        );

        orphanToken.transfer(owner1, 10000e18);

        // Try stakeLiquidity - should revert
        vm().prank(owner1);
        orphanToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(orphanToken), 1000e18, 1000e18, 10, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.TokenNotRegistered.selector, address(orphanToken)),
            "Should revert for unregistered token"
        );

        // Try settleFees - should revert
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.settleFees.selector, address(orphanToken)),
            abi.encodeWithSelector(IStakeErrors.TokenNotRegistered.selector, address(orphanToken)),
            "settleFees should revert for unregistered token"
        );
    }

    function testMissingPairReverts() external {
        LOVE20Token noPairToken = new LOVE20Token(
            "No Pair Token",
            "NOPAIR",
            1000000e18,
            2000000e18,
            address(this),
            address(this),
            address(parentToken)
        );
        mockLaunch.register(address(noPairToken));
        noPairToken.transfer(owner1, 10000e18);

        vm().prank(owner1);
        noPairToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(noPairToken), 1000e18, 1000e18, 10, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.PairMissing.selector, address(noPairToken)),
            "Should revert when the community has no pair"
        );

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.settleFees.selector, address(noPairToken)),
            abi.encodeWithSelector(IStakeErrors.PairMissing.selector, address(noPairToken)),
            "settleFees should revert when the community has no pair"
        );
    }

    function testStakeLiquidityRevertsWhenTransferReturnsFalse() external {
        FalseReturningToken falseToken = new FalseReturningToken(address(parentToken));
        mockLaunch.register(address(falseToken));
        MockPair falsePair = new MockPair(address(falseToken), address(parentToken));
        pairFactory.setPair(address(falseToken), address(parentToken), address(falsePair));

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(falseToken), 1000e18, 1000e18, 10, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(SafeERC20.SafeERC20FailedOperation.selector, address(falseToken)),
            "Should revert when the token transfer returns false"
        );
    }

    function testStakeLiquidityRevertsWhenAlreadyUnlocking() external {
        // Stake first
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Request unstake
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        // Try to stake again while unlocking - should revert
        vm().prank(owner1);
        childToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(childToken), 1000e18, 1000e18, 10, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.UnstakeAlreadyRequested.selector, address(childToken), memberId1),
            "Should revert when already unlocking"
        );
    }

    function testStakeBoostRevertsWhenAlreadyUnlocking() external {
        // Stake first
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Request unstake
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        // Try to boost while unlocking - should revert
        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.stakeBoost.selector, address(childToken), 500e18, 10, memberId1, type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.UnstakeAlreadyRequested.selector, address(childToken), memberId1),
            "Should revert when already unlocking"
        );
    }

    function testStakeBoostRevertsWithDecreasingPhases() external {
        // Stake with 10 phases
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Try to boost with 5 phases - should revert
        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.stakeBoost.selector, address(childToken), 500e18, 5, memberId1, type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.PromisedWaitingPhasesDecreased.selector, 5, 10),
            "Should revert when decreasing promised phases"
        );
    }

    function testWithdrawRevertsAfterPositionCleared() external {
        // Stake and unstake
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        // Advance time
        phase.setPhase(12);

        // Withdraw
        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId1, type(uint256).max);

        // Verify shares are cleared
        (uint256 shares, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        require(shares == 0, "Shares should be zero");

        // Try to withdraw again; the position was cleared, so no unlock request remains.
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.withdraw.selector, address(childToken), memberId1, type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.UnstakeNotRequested.selector, address(childToken), memberId1),
            "Should revert with no unlock request"
        );
    }

    function testMergeStakeRevertsWithEmptySource() external {
        // Only stake in target, not source
        stakeAsOwner(owner1, memberId3, 1000e18, 1000e18, 10);

        // Try to merge from empty source - should revert
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.mergeStake.selector, address(childToken), memberId1, memberId3),
            abi.encodeWithSelector(IStakeErrors.NoStakedLiquidity.selector, address(childToken), memberId1),
            "Should revert with empty source"
        );
    }

    function testMergeStakeRevertsWithWrongOwner() external {
        // Stake with owner1's memberId1
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Try to merge using owner2 (who doesn't own memberId1) - should revert
        vm().prank(owner2);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.mergeStake.selector, address(childToken), memberId1, memberId2),
            abi.encodeWithSelector(IStakeErrors.NotMemberOwner.selector, memberId1),
            "Should revert when not member owner"
        );
    }

    function testStakeBoostRevertsWithZeroAmount() external {
        // Stake first
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Try to boost with zero amount - should revert
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.stakeBoost.selector, address(childToken), 0, 10, memberId1, type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.ZeroBoostAmount.selector),
            "Should revert with zero boost amount"
        );
    }

    function testSettleFeesRespectsPhaseGuard() external {
        // Stake large amount to ensure settlementUnit is meaningful
        stakeAsOwner(owner1, memberId1, 10000e18, 10000e18, 10);

        // Simulate significant fees and fund stake contract for burn
        childToken.transfer(address(stake), 10000e18);
        parentToken.transfer(address(stake), 10000e18);
        childToken.transfer(address(pair), 5000e18);
        parentToken.transfer(address(pair), 5000e18);
        pair.setReserves(115000e18, 115000e18);

        // First settlement in phase 1
        vm().prank(owner1);
        stake.settleFees(address(childToken));

        uint256 burnedAfterFirst = stake.totalBurnedToken(address(childToken));
        require(burnedAfterFirst > 0, "Should burn in first settlement");

        // Add more fees in same phase
        childToken.transfer(address(stake), 10000e18);
        parentToken.transfer(address(stake), 10000e18);
        childToken.transfer(address(pair), 5000e18);
        parentToken.transfer(address(pair), 5000e18);
        pair.setReserves(120000e18, 120000e18);

        // Second settlement in same phase - should execute but phase guard prevents _realizeFees
        vm().prank(owner1);
        stake.settleFees(address(childToken));

        uint256 burnedAfterSecond = stake.totalBurnedToken(address(childToken));

        // No additional burn should happen due to phase guard
        require(burnedAfterSecond == burnedAfterFirst, "Should not burn again in same phase");
    }

    // ============ Boost History Round Boundary Tests ============

    function testBoostHistoryCompletedRound() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Add boost at round 1
        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 500e18, 10, memberId1, type(uint256).max);

        uint256 boostAtRound1 = stake.validBoostShares(address(childToken), 1, memberId1);
        require(boostAtRound1 == 500e18, "Should have boost at round 1");

        // Move to round 5
        phase.setPhase(5);

        // Query completed round 1
        uint256 boostStillAtRound1 = stake.validBoostShares(address(childToken), 1, memberId1);
        require(boostStillAtRound1 == 500e18, "Should still have boost at round 1");
    }

    function testBoostHistoryNoRecordRound() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Add boost at round 1
        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 500e18, 10, memberId1, type(uint256).max);

        // Move to round 5
        phase.setPhase(5);

        // Query round 3 (no record, should return latest not later than round 3)
        uint256 boostAtRound3 = stake.validBoostShares(address(childToken), 3, memberId1);
        require(boostAtRound3 == 500e18, "Should return latest boost not later than round 3");
    }

    function testBoostHistoryExplicitZeroRound() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Add boost at round 1
        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 500e18, 10, memberId1, type(uint256).max);

        // Unstake at round 1 (decreases boost history to 0)
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        // Query should return 0
        uint256 boostAfterUnstake = stake.validBoostShares(address(childToken), 1, memberId1);
        require(boostAfterUnstake == 0, "Should return 0 after unstake");
    }

    // ============ Fee Settlement Guard Tests ============

    function testSettleFeesThresholdUnit() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Simulate fees by increasing reserves
        uint256 feeAmount = 100e18;
        childToken.transfer(address(pair), feeAmount);
        parentToken.transfer(address(pair), feeAmount);
        pair.setReserves(101100e18, 101100e18);

        vm().prank(owner1);
        stake.settleFees(address(childToken));

        // Check that some fees were processed
        (, , , uint256 feeLpAfter, , , ,) = stake.totalStake(address(childToken));
        require(feeLpAfter > 0, "Should have remaining fee LP");
    }

    function testSettleFeesSkipsWhenBelowThreshold() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Simulate tiny fees (below threshold)
        childToken.transfer(address(pair), 1e18);
        parentToken.transfer(address(pair), 1e18);
        pair.setReserves(101001e18, 101001e18);

        vm().prank(owner1);
        stake.settleFees(address(childToken));

        // Fees should be reclassified but not realized
        (, , , uint256 feeLp, , , ,) = stake.totalStake(address(childToken));
        require(feeLp > 0, "Should have fee LP");

        uint256 totalBurnedBefore = stake.totalBurnedToken(address(childToken));

        // Advance phase and settle again
        phase.setPhase(2);
        vm().prank(owner1);
        stake.settleFees(address(childToken));

        uint256 totalBurnedAfter = stake.totalBurnedToken(address(childToken));
        require(totalBurnedAfter == totalBurnedBefore, "Should not burn when below threshold");
    }

    function testSettleFeesNewPhaseAllowsNewSettlement() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Simulate fees
        childToken.transfer(address(pair), 10000e18);
        parentToken.transfer(address(pair), 10000e18);
        // Provide tokens for swap
        childToken.transfer(address(stake), 10000e18);
        pair.setReserves(111000e18, 111000e18);

        // First settlement in phase 1
        vm().prank(owner1);
        stake.settleFees(address(childToken));

        uint256 totalBurnedPhase1 = stake.totalBurnedToken(address(childToken));

        // Add more fees and move to phase 2
        childToken.transfer(address(pair), 10000e18);
        parentToken.transfer(address(pair), 10000e18);
        // Provide more tokens for second swap
        childToken.transfer(address(stake), 10000e18);
        pair.setReserves(122000e18, 122000e18);
        phase.setPhase(2);

        // Second settlement should work in new phase
        vm().prank(owner1);
        stake.settleFees(address(childToken));

        uint256 totalBurnedPhase2 = stake.totalBurnedToken(address(childToken));
        require(totalBurnedPhase2 > totalBurnedPhase1, "Should burn more in new phase");
    }

    // ============ Boost History Attribution Tests ============

    function testBoostUnlockAttributionRemainsOnMember() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 500e18, 10, memberId1, type(uint256).max);

        uint256 boostBefore = stake.validBoostShares(address(childToken), 1, memberId1);
        require(boostBefore == 500e18, "Should have 500 boost");

        // Unstake decreases boost history
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        uint256 boostAfterUnstake = stake.validBoostShares(address(childToken), 1, memberId1);
        require(boostAfterUnstake == 0, "Boost should be removed from history");
    }

    function testMergeMovesBoostHistory() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 500e18, 10, memberId1, type(uint256).max);

        uint256 sourceBoostBefore = stake.validBoostShares(address(childToken), 1, memberId1);
        uint256 targetBoostBefore = stake.validBoostShares(address(childToken), 1, memberId3);
        require(sourceBoostBefore == 500e18, "Source should have boost");
        require(targetBoostBefore == 0, "Target should have no boost");

        // Merge
        phase.setPhase(20);
        vm().prank(owner1);
        stake.mergeStake(address(childToken), memberId1, memberId3);

        uint256 sourceBoostAfter = stake.validBoostShares(address(childToken), 20, memberId1);
        uint256 targetBoostAfter = stake.validBoostShares(address(childToken), 20, memberId3);

        require(sourceBoostAfter == 0, "Source boost should be moved");
        require(targetBoostAfter == 500e18, "Target should receive boost");
        require(
            stake.totalValidBoostSharesAdded(address(childToken), 20) == sourceBoostBefore,
            "moving boost does not add to community history"
        );
        require(
            stake.totalValidBoostSharesRemoved(address(childToken), 20) == 0,
            "moving boost does not remove from community history"
        );
    }

    // ============ Reserve Boundary Tests ============

    function testReservesZeroBeforeFirstStake() external view {
        (uint256 totalShares, uint256 totalLp, , , , , ,) = stake.totalStake(address(childToken));
        require(totalShares == 0, "Should have no shares initially");
        require(totalLp == 0, "Should have no LP initially");
    }

    function testPairReservesUpdateAfterStake() external {
        (uint112 reserve0Before, uint112 reserve1Before, ) = pair.getReserves();

        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        (uint112 reserve0After, uint112 reserve1After, ) = pair.getReserves();
        require(reserve0After > reserve0Before, "Reserve0 should increase");
        require(reserve1After > reserve1Before, "Reserve1 should increase");
    }


    // ============ NFT Ownership Tests ============

    function testStakeRevertsWithZeroMemberId() external {
        vm().prank(owner1);
        childToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        vm().expectRevert(
            abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, uint256(0))
        );
        stake.stakeLiquidity(address(childToken), 1000e18, 1000e18, 10, 0, type(uint256).max);
    }

    /// @notice Parameters are checked before existence, so a zero amount wins over an unknown memberId.
    function testStakeLiquidityChecksAmountBeforeExistence() external {
        vm().prank(address(0xBEEF));
        vm().expectRevert(abi.encodeWithSelector(IStakeErrors.ZeroTokenAmount.selector));
        stake.stakeLiquidity(address(childToken), 0, 0, 10, memberId1, type(uint256).max);
    }

    function testStakeBoostChecksAmountBeforeExistence() external {
        vm().prank(owner2);
        vm().expectRevert(abi.encodeWithSelector(IStakeErrors.ZeroBoostAmount.selector));
        stake.stakeBoost(address(childToken), 0, 10, memberId1, type(uint256).max);
    }

    function testUnstakeChecksOwnerBeforeToken() external {
        vm().prank(owner2);
        vm().expectRevert(abi.encodeWithSelector(IStakeErrors.NotMemberOwner.selector, memberId1));
        stake.unstake(address(0xDEAD), memberId1);
    }

    function testWithdrawChecksOwnerBeforeToken() external {
        vm().prank(owner2);
        vm().expectRevert(abi.encodeWithSelector(IStakeErrors.NotMemberOwner.selector, memberId1));
        stake.withdraw(address(0xDEAD), memberId1, type(uint256).max);
    }

    function testMergeRevertsWhenSourceEqualsTarget() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        vm().expectRevert(
            abi.encodeWithSelector(
                IStakeErrors.SourceEqualsTarget.selector, memberId1
            )
        );
        stake.mergeStake(address(childToken), memberId1, memberId1);
    }

    function testMergeRevertsWithZeroTargetMemberId() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        vm().expectRevert(
            abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, uint256(0))
        );
        stake.mergeStake(address(childToken), memberId1, 0);
    }

    function testMergeRevertsWithZeroSourceMemberId() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        vm().expectRevert(
            abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, uint256(0))
        );
        stake.mergeStake(address(childToken), 0, memberId1);
    }


    // ============ Extreme Value Boundary Tests ============

    function testStakeLiquidityWithMinimumPromisedPhases() external {
        (uint256 govPower, uint256 shares) = stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 1);
        require(shares > 0, "Should mint shares");
        require(govPower == shares * 1, "Governance power should be shares * 1");
    }

    function testStakeLiquidityWithMaximumPromisedPhases() external {
        (uint256 govPower, uint256 shares) = stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 100);
        require(shares > 0, "Should mint shares");
        require(govPower == shares * 100, "Governance power should be shares * 100");
    }

    function testMultipleStakesAccumulate() external {
        stakeAsOwner(owner1, memberId1, 100e18, 100e18, 10);
        (uint256 shares1, , , , , ,) = stake.memberStake(address(childToken), memberId1);

        stakeAsOwner(owner1, memberId1, 100e18, 100e18, 10);
        (uint256 shares2, , , , , ,) = stake.memberStake(address(childToken), memberId1);

        require(shares2 > shares1, "Shares should accumulate");
    }

    function testTotalGovPowerTracking() external {
        uint256 govPowerBefore = _totalGovPower(address(childToken));
        require(govPowerBefore == 0, "Should start at zero");

        (uint256 govPowerAdded, ) = stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        uint256 govPowerAfter = _totalGovPower(address(childToken));
        require(govPowerAfter == govPowerAdded, "Total governance power should match added");
    }

    function testTotalGovPowerDecreasesOnUnstake() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        uint256 govPowerBefore = _totalGovPower(address(childToken));

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        uint256 govPowerAfter = _totalGovPower(address(childToken));
        require(govPowerAfter == 0, "Total governance power should be zero after unstake");
        require(govPowerBefore > 0, "Should have had governance power before");
    }

    // ============ Precise Withdraw Validation Tests ============

    function testWithdrawReturnsCorrectTokenAmounts() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        uint256 childBalanceBefore = childToken.balanceOf(owner1);
        uint256 parentBalanceBefore = parentToken.balanceOf(owner1);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);
        phase.setPhase(12);

        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId1, type(uint256).max);

        uint256 childBalanceAfter = childToken.balanceOf(owner1);
        uint256 parentBalanceAfter = parentToken.balanceOf(owner1);

        require(childBalanceAfter > childBalanceBefore, "Should receive child tokens");
        require(parentBalanceAfter > parentBalanceBefore, "Should receive parent tokens");
    }

    function testMemberStakeShowsCorrectAmountsBeforeWithdraw() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        (
            uint256 liquidityShares,
            uint256 boostShares,
            uint256 promisedPhases,
            uint256 unlockPhase,
            uint256 tokenAmount,
            uint256 parentTokenAmount,
            uint256 firstGovPowerRound
        ) = stake.memberStake(address(childToken), memberId1);

        require(firstGovPowerRound == phase.currentPhase(), "First governance power round should be the staking round");
        require(liquidityShares > 0, "Should have liquidity shares");
        require(boostShares == 0, "Should have no boost shares");
        require(promisedPhases == 10, "Should have 10 promised phases");
        require(unlockPhase == 0, "Should not be unlocking");
        require(tokenAmount > 0, "Should show token amount");
        require(parentTokenAmount > 0, "Should show parent token amount");
    }

    // ============ Complete Fee Cycle Tests ============

    function testFeeCycleFromStakeToSettlement() external {
        // Initial stake
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        uint256 totalBurnedBefore = stake.totalBurnedToken(address(childToken));
        uint256 parentBurnedBefore = stake.totalParentTokenBurned(address(childToken));

        // Simulate trading fees (much larger to exceed threshold)
        // Need to provide enough tokens to MockRouter for the swap
        childToken.transfer(address(pair), 10000e18);
        parentToken.transfer(address(pair), 10000e18);
        // Also give stake contract enough tokens for burn after swap
        childToken.transfer(address(stake), 10000e18);
        pair.setReserves(111000e18, 111000e18);

        // Settle fees
        vm().prank(owner1);
        stake.settleFees(address(childToken));

        uint256 totalBurnedAfter = stake.totalBurnedToken(address(childToken));
        uint256 parentBurnedAfter = stake.totalParentTokenBurned(address(childToken));

        require(totalBurnedAfter > totalBurnedBefore, "Should burn tokens");
        require(parentBurnedAfter > parentBurnedBefore, "Should burn parent tokens");
    }

    function testFeeClassificationMaintainsTotalLp() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        stake.totalStake(address(childToken));

        // Simulate fees
        childToken.transfer(address(pair), 50e18);
        parentToken.transfer(address(pair), 50e18);
        pair.setReserves(101050e18, 101050e18);

        // Settle (reclassifies but may not burn if below threshold)
        vm().prank(owner1);
        stake.settleFees(address(childToken));

        (, uint256 totalLpAfter, uint256 withdrawableLp, uint256 feeLp, , , ,) =
            stake.totalStake(address(childToken));

        require(totalLpAfter == withdrawableLp + feeLp, "Total should equal sum of parts");
    }


    // ============ Additional Error Path Tests ============

    function testUnstakeRevertsWithoutLiquidity() external {
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.unstake.selector, address(childToken), memberId1),
            abi.encodeWithSelector(IStakeErrors.NoStakedLiquidity.selector, address(childToken), memberId1),
            "Should revert when no liquidity staked"
        );
    }

    function testWithdrawRevertsWithoutUnstake() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.withdraw.selector, address(childToken), memberId1, type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.UnstakeNotRequested.selector, address(childToken), memberId1),
            "Should revert when unstake not requested"
        );
    }

    function testMergeRevertsWhenTargetUnlocking() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        stakeAsOwner(owner1, memberId3, 500e18, 500e18, 10);

        // Target starts unstaking
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId3);

        // Try to merge into unlocking target
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.mergeStake.selector, address(childToken), memberId1, memberId3),
            abi.encodeWithSelector(IStakeErrors.UnstakeAlreadyRequested.selector, address(childToken), memberId3),
            "Should revert when target is unlocking"
        );
    }

    function testMergeRevertsWhenSourceUnlocking() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Source starts unstaking
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        // Try to merge from unlocking source
        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(Stake.mergeStake.selector, address(childToken), memberId1, memberId3),
            abi.encodeWithSelector(IStakeErrors.UnstakeAlreadyRequested.selector, address(childToken), memberId1),
            "Should revert when source is unlocking"
        );
    }

    // ============ Advanced Coverage Tests ============

    function testStakeLiquidityEmitsCorrectEvent() external {
        // A 2:1 pool makes the two deposited amounts differ, so swapping them in the payload is observable.
        childToken.transfer(address(pair), 100000e18);
        pair.setReserves(200000e18, 100000e18);

        stakeAsOwner(owner1, memberId1, 2000e18, 1000e18, 10);
        // A first stake at a lower promised phase gives the measured call a power delta below the total.
        stakeAsOwner(owner2, memberId2, 2000e18, 1000e18, 5);

        (uint256 memberSharesBefore,,,,,,) = stake.memberStake(address(childToken), memberId2);
        vm().recordLogs();
        (uint256 govPower, uint256 shares) = stakeAsOwner(owner2, memberId2, 2000e18, 1000e18, 10);
        require(govPower > 0, "Should add governance power");
        require(shares > 0, "Should add shares");

        (uint256 totalLiquidityShares, , uint256 withdrawableAfter, , , , ,) = stake.totalStake(address(childToken));
        uint256 totalGovPower = _totalGovPower(address(childToken));
        Vm.Log[] memory logs = vm().getRecordedLogs();
        bytes32 topic = keccak256(
            "LiquidityStaked(address,uint256,uint256,address,address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"
        );
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(stake) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != topic) continue;
            require(logs[i].topics.length == 4, "three indexed arguments");
            require(logs[i].topics[1] == bytes32(uint256(uint160(address(childToken)))), "event token");
            require(logs[i].topics[2] == bytes32(uint256(1)), "event round");
            require(logs[i].topics[3] == bytes32(memberId2), "event member");
            LiquidityStakedEventData memory eventData = _decodeLiquidityStaked(logs[i].data);
            require(eventData.tokenAmount == 2000e18, "event token amount");
            require(eventData.parentTokenAmount == 1000e18, "event parent amount");
            require(eventData.tokenAmount != eventData.parentTokenAmount, "the two deposit amounts must be tellable apart");
            require(eventData.promisedWaitingPhases == 10, "event promised phases");
            require(eventData.prevPromisedWaitingPhases == 5, "event previous promised phases");
            require(eventData.govPowerAdded == govPower, "event power delta matches the return value");
            require(
                eventData.govPowerAdded == (memberSharesBefore + shares) * 10 - memberSharesBefore * 5,
                "event power delta"
            );
            require(eventData.caller == owner2, "event caller");
            require(eventData.memberOwner == owner2, "event member owner");
            require(eventData.liquiditySharesAdded == shares, "event shares added");
            require(eventData.liquidityShares == memberSharesBefore + shares, "event member shares");
            require(eventData.totalLiquidityShares == totalLiquidityShares, "event global shares");
            require(eventData.totalGovPower == totalGovPower, "event total governance power");
            require(eventData.totalWithdrawableLp == withdrawableAfter, "event total withdrawable");
            found = true;
        }
        require(found, "missing LiquidityStaked");
    }

    function testSettleFeesEmitsCorrectEvent() external {
        stakeAsOwner(owner1, memberId1, 10000e18, 10000e18, 10);
        childToken.transfer(address(stake), 10000e18);
        parentToken.transfer(address(stake), 10000e18);
        childToken.transfer(address(pair), 5000e18);
        parentToken.transfer(address(pair), 5000e18);
        // Asymmetric reserves make the burn's two sides differ, so the parent side cannot be swapped with
        // the token side without the payload changing.
        childToken.transfer(address(pair), 35000e18);
        pair.setReserves(150000e18, 100000e18);

        uint256 settlementUnit = pair.totalSupply() * FEE_SETTLEMENT_RATIO / 1e18;
        // `pair.burn` pays both sides pro rata; the expectation comes from the reserves directly.
        uint256 expectedParentBurned = settlementUnit * 100000e18 / pair.totalSupply();
        vm().recordLogs();
        vm().prank(owner1);
        stake.settleFees(address(childToken));

        (, , , uint256 totalFeeLpAfter, , , ,) = stake.totalStake(address(childToken));
        Vm.Log[] memory logs = vm().getRecordedLogs();
        bytes32 topic = keccak256("FeesSettled(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)");
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(stake) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != topic) continue;
            require(logs[i].topics.length == 3, "two indexed arguments");
            require(logs[i].topics[1] == bytes32(uint256(uint160(address(childToken)))), "event token");
            require(uint256(logs[i].topics[2]) == 1, "event round");
            (uint256 feeLpBurned, uint256 tokenBurned, uint256 parentTokenBurned, uint256 burnedTotal, uint256 parentBurnedTotal, uint256 totalFeeLp_) =
                abi.decode(logs[i].data, (uint256, uint256, uint256, uint256, uint256, uint256));
            require(feeLpBurned == settlementUnit, "event fee burned equals one unit");
            require(tokenBurned > 0, "event token burn");
            require(parentTokenBurned == expectedParentBurned, "event parent burn matches the pair payout");
            require(tokenBurned != parentTokenBurned, "the two burned amounts must be tellable apart");
            require(burnedTotal == stake.totalBurnedToken(address(childToken)), "event burned total");
            require(
                parentBurnedTotal == stake.totalParentTokenBurned(address(childToken)),
                "event parent burned total"
            );
            require(totalFeeLp_ == totalFeeLpAfter, "event total fee");
            require(totalFeeLp_ != feeLpBurned, "total and burned must be distinguishable");
            found = true;
        }
        require(found, "missing FeesSettled");
    }

    function testStakeBoostEmitsCorrectEvent() external {
        (, uint256 memberShares) = stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);
        vm().prank(owner2);
        childToken.approve(address(stake), 1000e18);

        // A warm-up stake gives the measured call a non-zero history and a non-zero power delta.
        vm().prank(owner2);
        stake.stakeBoost(address(childToken), 25e18, 10, memberId2, type(uint256).max);

        // A member that unlocks before the measured call keeps `totalBoostShares` and
        // `totalValidBoostShares` apart: the balance still counts it, the round history does not.
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        vm().prank(owner1);
        childToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 100e18, 10, memberId1, type(uint256).max);
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        // A still-active booster keeps the global cumulated total off the measured member's balance.
        stakeAsOwner(owner1, memberId3, 1000e18, 1000e18, 10);
        vm().prank(owner1);
        childToken.approve(address(stake), 40e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 40e18, 10, memberId3, type(uint256).max);

        vm().recordLogs();
        vm().prank(owner2);
        stake.stakeBoost(address(childToken), 50e18, 12, memberId2, type(uint256).max);

        Vm.Log[] memory logs = vm().getRecordedLogs();
        bytes32 topic = keccak256(
            "BoostStaked(address,uint256,uint256,address,address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"
        );
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(stake) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != topic) continue;
            require(logs[i].topics.length == 4, "three indexed arguments");
            require(logs[i].topics[1] == bytes32(uint256(uint160(address(childToken)))), "event token");
            require(logs[i].topics[2] == bytes32(uint256(1)), "event round");
            require(logs[i].topics[3] == bytes32(memberId2), "event member");
            BoostStakedEventData memory eventData = _decodeBoostStaked(logs[i].data);
            require(eventData.boostAmount == 50e18, "event boost amount");
            require(eventData.promisedWaitingPhases == 12, "event promised waiting phases");
            require(eventData.prevPromisedWaitingPhases == 10, "event previous promised phases");
            require(eventData.prevPromisedWaitingPhases != eventData.promisedWaitingPhases, "old and new differ");
            require(eventData.caller == owner2, "event caller");
            require(eventData.memberOwner == owner2, "event member owner");
            require(eventData.govPowerAdded == memberShares * 2, "event power delta");
            require(eventData.govPower == memberShares * 12, "event member governance power");
            require(eventData.govPower != eventData.govPowerAdded, "the delta and the total must be tellable apart");
            require(eventData.boostShares == 75e18, "event member boost");
            require(eventData.totalBoostShares == 215e18, "event global boost");
            (, , , , uint256 balanceBoostTotal, , ,) = stake.totalStake(address(childToken));
            require(eventData.totalBoostShares == balanceBoostTotal, "the event balance total matches totalStake");
            require(eventData.totalValidBoostShares == 115e18, "event global valid boost");
            require(
                eventData.totalValidBoostShares == stake.totalValidBoostShares(address(childToken), 1),
                "event total matches the community ledger"
            );
            require(eventData.totalGovPower == _totalGovPower(address(childToken)), "event total governance power");
            found = true;
        }
        require(found, "missing BoostStaked");
    }

    function testUnstakeEmitsCorrectEvent() external {
        // A member that unlocked earlier keeps the balance total above the round history, and a member
        // that did not keeps the global cumulated boost non-zero: the four readings stay distinct.
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        vm().prank(owner1);
        childToken.approve(address(stake), 300e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 300e18, 10, memberId1, type(uint256).max);
        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        stakeAsOwner(owner1, memberId3, 1000e18, 1000e18, 10);
        vm().prank(owner1);
        childToken.approve(address(stake), 100e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 100e18, 10, memberId3, type(uint256).max);

        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        vm().recordLogs();
        vm().prank(owner2);
        stake.unstake(address(childToken), memberId2);

        (uint256 shares, , , uint256 unlock, , ,) = stake.memberStake(address(childToken), memberId2);
        require(shares > 0, "Shares should still exist");
        require(unlock == 1, "Unlock should be marked");

        (, , , , uint256 balanceBoost, , ,) = stake.totalStake(address(childToken));
        require(balanceBoost == 400e18, "the unlocked boost still counts in the balance total");

        Vm.Log[] memory logs = vm().getRecordedLogs();
        bytes32 topic = keccak256("Unstaked(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)");
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(stake) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != topic) continue;
            require(logs[i].topics.length == 4, "three indexed arguments");
            require(logs[i].topics[1] == bytes32(uint256(uint160(address(childToken)))), "event token");
            require(logs[i].topics[2] == bytes32(uint256(1)), "event round");
            require(logs[i].topics[3] == bytes32(memberId2), "event member");
            (
                uint256 promisedWaitingPhases,
                uint256 govPowerRemoved,
                uint256 liquidityShares,
                uint256 boostShares,
                uint256 totalValidBoostShares,
                uint256 totalGovPower
            ) = abi.decode(logs[i].data, (uint256, uint256, uint256, uint256, uint256, uint256));
            require(promisedWaitingPhases == 10, "event promised phases");
            require(liquidityShares == shares, "event member shares");
            require(govPowerRemoved == liquidityShares * 10, "event removed governance power");
            require(boostShares == 0, "event member boost");
            require(totalValidBoostShares == 100e18, "event global valid boost");
            require(
                totalValidBoostShares == stake.totalValidBoostShares(address(childToken), 1),
                "event total matches the community ledger"
            );
            require(totalGovPower == _totalGovPower(address(childToken)), "event total governance power");
            require(totalGovPower != totalValidBoostShares, "vote and boost totals stay apart");
            found = true;
        }
        require(found, "missing Unstaked");
    }

    function testWithdrawEmitsCorrectEvent() external {
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);
        (uint256 sharesBefore, , , , , ,) = stake.memberStake(address(childToken), memberId2);
        vm().prank(owner2);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner2);
        stake.stakeBoost(address(childToken), 500e18, 10, memberId2, type(uint256).max);

        vm().prank(owner2);
        stake.unstake(address(childToken), memberId2);

        phase.setPhase(12);

        (uint256 totalSharesBefore, , uint256 withdrawableBefore, , , , ,) =
            stake.totalStake(address(childToken));
        uint256 expectedLp = (sharesBefore * withdrawableBefore) / totalSharesBefore;
        require(expectedLp > 0, "the fixture must burn a non-zero LP");

        vm().recordLogs();
        vm().prank(owner2);
        stake.withdraw(address(childToken), memberId2, type(uint256).max);

        (uint256 shares, , , , , ,) = stake.memberStake(address(childToken), memberId2);
        require(shares == 0, "Shares should be cleared");

        Vm.Log[] memory logs = vm().getRecordedLogs();
        bytes32 topic = keccak256(
            "StakeWithdrawn(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"
        );
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(stake) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != topic) continue;
            require(logs[i].topics.length == 4, "three indexed arguments");
            require(logs[i].topics[2] == bytes32(uint256(12)), "event round");
            require(logs[i].topics[3] == bytes32(memberId2), "event member");
            StakeWithdrawnEventData memory eventData = _decodeStakeWithdrawn(logs[i].data);
            require(eventData.promisedWaitingPhases == 10, "event promised phases");
            require(eventData.liquidityShares == sharesBefore, "event liquidity shares");
            require(eventData.boostShares == 500e18, "event boost shares");
            require(eventData.withdrawableLpBurned == expectedLp, "burned LP equals the converted share");
            require(eventData.withdrawableLpToMember == 0, "the burn branch hands nothing to the member");
            require(eventData.totalLiquidityShares == 0, "event global liquidity shares");
            require(eventData.totalBoostShares == 0, "event global boost shares");
            require(eventData.totalWithdrawableLp == 0, "event total withdrawable");
            found = true;
        }
        require(found, "missing StakeWithdrawn");
    }

    function testFeesSettledPrecedesStakeWithdrawn() external {
        stakeAsOwner(owner1, memberId1, 10000e18, 10000e18, 10);
        childToken.transfer(address(stake), 10000e18);
        parentToken.transfer(address(stake), 10000e18);
        childToken.transfer(address(pair), 5000e18);
        parentToken.transfer(address(pair), 5000e18);
        pair.setReserves(115000e18, 115000e18);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);
        phase.setPhase(12);

        vm().recordLogs();
        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId1, type(uint256).max);

        Vm.Log[] memory logs = vm().getRecordedLogs();
        bytes32 feesTopic = keccak256("FeesSettled(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256)");
        bytes32 withdrawnTopic = keccak256(
            "StakeWithdrawn(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"
        );
        uint256 feesIndex = type(uint256).max;
        uint256 withdrawnIndex = type(uint256).max;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(stake) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] == feesTopic && feesIndex == type(uint256).max) feesIndex = i;
            if (logs[i].topics[0] == withdrawnTopic && withdrawnIndex == type(uint256).max) withdrawnIndex = i;
        }
        require(feesIndex != type(uint256).max, "missing FeesSettled");
        require(withdrawnIndex != type(uint256).max, "missing StakeWithdrawn");
        require(feesIndex < withdrawnIndex, "fees must settle before withdraw");
    }

    struct StakesMergedPayload {
        uint256 round;
        uint256 liquiditySharesMerged;
        uint256 boostSharesMerged;
        uint256 targetGovPower;
        uint256 targetLiquidityShares;
        uint256 targetBoostShares;
        uint256 targetPromisedWaitingPhases;
        uint256 prevSourceGovPower;
        uint256 prevSourcePromisedWaitingPhases;
        uint256 totalGovPower;
    }

    function testMergeStakeEmitsTargetPostState() external {
        (, uint256 shares) = stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);
        // A non-empty target keeps `liquiditySharesMerged` and `targetLiquidityShares` apart.
        (, uint256 targetSharesBefore) = stakeAsOwner(owner1, memberId3, 500e18, 500e18, 10);
        vm().prank(owner1);
        childToken.approve(address(stake), 50e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 50e18, 10, memberId3, type(uint256).max);
        // A third position keeps `targetGovPower` and `totalGovPower` apart.
        stakeAsOwner(owner1, memberId1, 400e18, 400e18, 10);

        vm().recordLogs();
        phase.setPhase(20);
        vm().prank(owner2);
        stake.mergeStake(address(childToken), memberId2, memberId3);

        Vm.Log[] memory logs = vm().getRecordedLogs();
        bytes32 topic = keccak256(
            "StakesMerged(address,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256,uint256)"
        );
        bool found;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].emitter != address(stake) || logs[i].topics.length == 0) continue;
            if (logs[i].topics[0] != topic) continue;
            require(logs[i].topics.length == 4, "three indexed arguments");
            require(logs[i].topics[1] == bytes32(uint256(uint160(address(childToken)))), "event token");
            require(logs[i].topics[2] == bytes32(memberId2), "event source member");
            require(logs[i].topics[3] == bytes32(memberId3), "event target member");
            StakesMergedPayload memory payload = abi.decode(logs[i].data, (StakesMergedPayload));
            require(payload.round == 20, "event round is not indexed");
            require(payload.liquiditySharesMerged == shares, "event merged shares");
            require(payload.boostSharesMerged == 0, "event merged boost");
            require(payload.targetLiquidityShares == shares + targetSharesBefore, "event target shares");
            require(payload.targetBoostShares == 50e18, "event target boost");
            require(payload.targetPromisedWaitingPhases == 10, "event target phases");
            require(payload.targetGovPower == (shares + targetSharesBefore) * 10, "event target governance power");
            require(payload.prevSourceGovPower == shares * 10, "event source governance power before the merge");
            require(payload.prevSourcePromisedWaitingPhases == 10, "event source phases before the merge");
            require(
                payload.totalGovPower == _totalGovPower(address(childToken)),
                "event total governance power after the merge"
            );
            require(payload.totalGovPower != payload.targetGovPower, "global and target governance power stay apart");
            found = true;
        }
        require(found, "missing StakesMerged");

        // The community total is not maintained on its own: it has to equal the sum of the members at
        // every write point, and the merge is the only one where the two ledgers move by different
        // amounts (the source is removed at its own waiting phases, the target is re-priced at its own).
        uint256 memberSum = _govPower(address(childToken), memberId1)
            + _govPower(address(childToken), memberId2) + _govPower(address(childToken), memberId3);
        require(memberSum > 0, "the fixture keeps the sum non-zero");
        require(
            _totalGovPower(address(childToken)) == memberSum, "the community total equals the sum of members"
        );
        require(_govPower(address(childToken), memberId2) == 0, "the merged source holds no governance power");
    }

    function testBoostIncreasesGlobalBoostShares() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        (, , , , uint256 globalBoostBefore, , ,) = stake.totalStake(address(childToken));

        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 500e18, 10, memberId1, type(uint256).max);

        (, , , , uint256 globalBoostAfter, , ,) = stake.totalStake(address(childToken));

        require(globalBoostAfter == globalBoostBefore + 500e18, "Global boost should increase");
    }

    function testWithdrawDecreasesGlobalBoostShares() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        childToken.approve(address(stake), 500e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 500e18, 10, memberId1, type(uint256).max);

        (, , , , uint256 globalBoostBefore, , ,) = stake.totalStake(address(childToken));

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);
        phase.setPhase(12);

        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId1, type(uint256).max);

        (, , , , uint256 globalBoostAfter, , ,) = stake.totalStake(address(childToken));

        require(globalBoostAfter == 0, "Global boost should be zero");
        require(globalBoostBefore > 0, "Should have had boost before");
    }


    // ============ View Function Coverage Tests ============

    function testPairAddressReturnsZeroForUnregistered() external view {
        address fakeToken = address(0xdead);
        address cachedPair = stake.pairAddress(fakeToken);
        require(cachedPair == address(0), "Should return zero for unregistered token");
    }

    function testGovPowerReturnsZeroAfterUnstake() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        uint256 govPowerBefore = _govPower(address(childToken), memberId1);
        require(govPowerBefore > 0, "Should have governance power before unstake");

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        uint256 govPowerAfter = _govPower(address(childToken), memberId1);
        require(govPowerAfter == 0, "Should have zero governance power after unstake");
    }

    function testGovPowerForNonExistentStake() external view {
        uint256 votes = _govPower(address(childToken), 999);
        require(votes == 0, "Should return zero for non-existent stake");
    }

    function testTotalStakeWithNoStakes() external view {
        (
            uint256 totalShares,
            uint256 totalLp,
            uint256 withdrawableLp,
            uint256 feeLp,
            uint256 totalBoost,
            uint256 tokenAmount,
            uint256 parentAmount,
            uint256 firstGovPowerRound
        ) = stake.totalStake(address(childToken));

        require(firstGovPowerRound == 0, "Community first governance power round should be zero");
        require(totalShares == 0, "Total shares should be zero");
        require(totalLp == 0, "Total LP should be zero");
        require(withdrawableLp == 0, "Withdrawable LP should be zero");
        require(feeLp == 0, "Fee LP should be zero");
        require(totalBoost == 0, "Total boost should be zero");
        require(tokenAmount == 0, "Token amount should be zero");
        require(parentAmount == 0, "Parent amount should be zero");
    }

    function testMemberStakeWithNoStake() external view {
        (
            uint256 shares,
            uint256 boost,
            uint256 phases,
            uint256 unlock,
            uint256 tokenAmount,
            uint256 parentAmount,
            uint256 firstGovPowerRound
        ) = stake.memberStake(address(childToken), memberId1);

        require(firstGovPowerRound == 0, "First governance power round should be zero");
        require(shares == 0, "Shares should be zero");
        require(boost == 0, "Boost should be zero");
        require(phases == 0, "Phases should be zero");
        require(unlock == 0, "Unlock should be zero");
        require(tokenAmount == 0, "Token amount should be zero");
        require(parentAmount == 0, "Parent amount should be zero");
    }

    function testTotalBurnedTokenStartsAtZero() external view {
        uint256 burned = stake.totalBurnedToken(address(childToken));
        require(burned == 0, "Should start at zero");
    }

    function testTotalParentTokenBurnedStartsAtZero() external view {
        uint256 burned = stake.totalParentTokenBurned(address(childToken));
        require(burned == 0, "Should start at zero");
    }

    function testTotalGovPowerStartsAtZero() external view {
        uint256 votes = _totalGovPower(address(childToken));
        require(votes == 0, "Should start at zero");
    }

    // ============ Multi-User Interaction Tests ============

    function testTwoUsersStakeIndependently() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        (uint256 shares1, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        (uint256 shares2, , , , , ,) = stake.memberStake(address(childToken), memberId2);

        require(shares1 > 0, "User 1 should have shares");
        require(shares2 > 0, "User 2 should have shares");
    }

    function testTotalStakeReflectsMultipleUsers() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        stakeAsOwner(owner2, memberId2, 500e18, 500e18, 10);

        (uint256 totalShares, , , , , , ,) = stake.totalStake(address(childToken));
        (uint256 shares1, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        (uint256 shares2, , , , , ,) = stake.memberStake(address(childToken), memberId2);

        require(totalShares == shares1 + shares2, "Global shares should equal sum");
    }

    function testOneUserWithdrawDoesNotAffectOther() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);
        phase.setPhase(12);

        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId1, type(uint256).max);

        (uint256 shares1, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        (uint256 shares2, , , , , ,) = stake.memberStake(address(childToken), memberId2);

        require(shares1 == 0, "User 1 should have no shares");
        require(shares2 > 0, "User 2 should still have shares");
    }

    // ============ Phase Transition Tests ============

    function testPhaseTransitionDoesNotBreakStake() external {
        phase.setPhase(1);
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        phase.setPhase(5);
        stakeAsOwner(owner1, memberId1, 500e18, 500e18, 10);

        (uint256 shares, , , , , ,) = stake.memberStake(address(childToken), memberId1);
        require(shares > 0, "Should accumulate shares across phases");
    }

    function testUnstakeInLaterPhaseWorks() external {
        phase.setPhase(1);
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        phase.setPhase(5);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        (, , , uint256 unlock, , ,) = stake.memberStake(address(childToken), memberId1);
        require(unlock == 5, "Unlock should be at phase 5");
    }

    // Test token ordering: when childToken is token1 (not token0)
    function testStakeWithTokenAsToken1() external {
        // Deploy new child token that will use a reversed pair
        LOVE20Token newChild = new LOVE20Token(
            "New Child",
            "NCHILD",
            1000000e18,
            2000000e18,
            address(this),
            address(this),
            address(parentToken)
        );
        mockLaunch.register(address(newChild));

        // Create a new pair with reversed token order (parent is token0, child is token1)
        MockPair reversedPair = new MockPair(address(parentToken), address(newChild));

        // Register the reversed pair in factory BEFORE any transfers
        pairFactory.setPair(address(newChild), address(parentToken), address(reversedPair));

        // Initialize pair reserves to 0 first
        reversedPair.setReserves(0, 0);

        // Transfer initial liquidity to pair
        parentToken.transfer(address(reversedPair), 100000e18);
        newChild.transfer(address(reversedPair), 100000e18);

        // Update reserves after transfer
        reversedPair.setReserves(100000e18, 100000e18);

        // Transfer tokens to owner1
        newChild.transfer(owner1, 100000e18);
        parentToken.transfer(owner1, 100000e18);

        // Stake with the reversed pair
        vm().prank(owner1);
        newChild.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        (, uint256 shares) = stake.stakeLiquidity(
            address(newChild),
            1000e18,
            1000e18,
            10,
            memberId1
        , type(uint256).max);

        require(shares > 0, "Should stake with reversed token order");

        // Withdraw to hit the else branch in _burnLp (line 689)
        vm().prank(owner1);
        stake.unstake(address(newChild), memberId1);

        phase.setPhase(12);

        // Fund the stake contract for withdrawal
        newChild.transfer(address(stake), 10000e18);

        vm().prank(owner1);
        stake.withdraw(address(newChild), memberId1, type(uint256).max);
    }

    // Test staking to empty pool (covers line 628)
    function testStakeToEmptyPool() external {
        // Create a new token with empty pair
        LOVE20Token emptyToken = new LOVE20Token(
            "Empty Token",
            "EMPTY",
            1000000e18,
            2000000e18,
            address(this),
            address(this),
            address(parentToken)
        );
        mockLaunch.register(address(emptyToken));

        MockPair emptyPair = new MockPair(address(emptyToken), address(parentToken));
        // Set reserves to 0 to simulate empty pool
        emptyPair.setReserves(0, 0);
        pairFactory.setPair(address(emptyToken), address(parentToken), address(emptyPair));

        emptyToken.transfer(owner1, 100000e18);

        vm().prank(owner1);
        emptyToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        (, uint256 shares) = stake.stakeLiquidity(
            address(emptyToken),
            1000e18,
            1000e18,
            10,
            memberId1
        , type(uint256).max);

        require(shares > 0, "Should handle empty pool");
    }


    // ============ Additional Error Path Coverage Tests ============

    function testStakeLiquidityRevertsWithInvalidToken() external {
        // Create a mock token that returns address(0) for parentTokenAddress
        // Unregistered tokens are rejected before Pair lookup.
        MockInvalidToken invalidToken = new MockInvalidToken();

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(invalidToken), 1000e18, 1000e18, 10, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.TokenNotRegistered.selector, address(invalidToken)),
            "Should revert with invalid token"
        );
    }

    function testAddLiquidityRevertsWithZeroLpMinted() external {
        // Create a pair that returns 0 LP when minting
        LOVE20Token zeroLpToken = new LOVE20Token(
            "Zero LP Token",
            "ZEROLP",
            1000000e18,
            2000000e18,
            address(this),
            address(this),
            address(parentToken)
        );
        mockLaunch.register(address(zeroLpToken));

        MockPairZeroMint zeroMintPair = new MockPairZeroMint(address(zeroLpToken), address(parentToken));
        pairFactory.setPair(address(zeroLpToken), address(parentToken), address(zeroMintPair));

        zeroLpToken.transfer(owner1, 100000e18);

        vm().prank(owner1);
        zeroLpToken.approve(address(stake), 1000e18);
        vm().prank(owner1);
        parentToken.approve(address(stake), 1000e18);

        vm().prank(owner1);
        _expectRevertData(
            address(stake),
            abi.encodeWithSelector(
                Stake.stakeLiquidity.selector, address(zeroLpToken), 1000e18, 1000e18, 10, memberId1
            , type(uint256).max),
            abi.encodeWithSelector(IStakeErrors.ZeroLiquidityMinted.selector),
            "Should revert with zero LP minted"
        );
    }

    // Test first branch of _optimalAmounts (line 632): excess parent token
    function testStakeWithExcessParentToken() external {
        // First stake to create reserves
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        // Second stake with MORE parent than needed (triggers first branch)
        vm().prank(owner2);
        childToken.approve(address(stake), 1000e18);
        vm().prank(owner2);
        parentToken.approve(address(stake), 1200e18); // Excess parent

        vm().prank(owner2);
        (, uint256 shares) = stake.stakeLiquidity(
            address(childToken),
            1000e18,
            1200e18, // More parent than optimal; the surplus stays with the caller
            10,
            memberId2
        , type(uint256).max);

        require(shares > 0, "Should stake with excess parent token");
    }

    // ============ Boost Stake Caps ============

    function testBoostStakeCapMatchesFormula() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        uint256 principal = stake.liquidityTokenAmount(address(childToken));
        require(principal == 1000e18, "principal ledger is the token side");
        uint256 mintedShare = (principal * childToken.totalSupply()) / childToken.MAX_SUPPLY();
        uint256 expectedTotalCap = mintedShare * stake.LIQUIDITY_TOKEN_EQUIVALENCE_FACTOR() * BOOST_STAKE_SUPPLY_FACTOR;
        uint256 totalGovPowerAtRound = _totalGovPower(address(childToken));
        uint256 memberGovPower = _govPower(address(childToken), memberId1);
        uint256 expectedMemberCap = (expectedTotalCap * memberGovPower / totalGovPowerAtRound) * BOOST_STAKE_MULTIPLIER;

        (uint256 memberCap, uint256 memberUsed) = stake.boostStakeCap(address(childToken), memberId1);
        require(memberCap == expectedMemberCap, "member cap formula");
        require(memberUsed == 0, "nothing used yet");
        (, , , , uint256 totalUsed, , ,) = stake.totalStake(address(childToken));
        require(totalUsed == 0, "aggregate tracker starts at zero");
    }

    function testBoostStakeRevertsAboveMemberCap() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        (uint256 memberCap,) = stake.boostStakeCap(address(childToken), memberId1);
        require(memberCap > 0, "expected a positive member cap");
        vm().prank(owner1);
        childToken.approve(address(stake), memberCap + 1);
        vm().prank(owner1);
        vm().expectRevert(
            abi.encodeWithSelector(
                IStakeErrors.BoostCapExceeded.selector, address(childToken), memberId1, memberCap + 1, memberCap
            )
        );
        stake.stakeBoost(address(childToken), memberCap + 1, 10, memberId1, type(uint256).max);
    }

    function testBoostStakeAllowsAggregateAboveBaseCap() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        uint256 principal = stake.liquidityTokenAmount(address(childToken));
        uint256 baseCap = ((principal * childToken.totalSupply()) / childToken.MAX_SUPPLY())
            * stake.LIQUIDITY_TOKEN_EQUIVALENCE_FACTOR() * BOOST_STAKE_SUPPLY_FACTOR;
        (uint256 memberCap2,) = stake.boostStakeCap(address(childToken), memberId2);
        require(baseCap > 0, "base cap zero");
        require(memberCap2 > 0, "member cap zero");

        // Each member stays inside its own cap; together they exceed the community base `C`.
        vm().prank(owner1);
        childToken.approve(address(stake), baseCap);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), baseCap, 10, memberId1, type(uint256).max);

        vm().prank(owner2);
        childToken.approve(address(stake), memberCap2);
        vm().prank(owner2);
        stake.stakeBoost(address(childToken), memberCap2, 10, memberId2, type(uint256).max);

        (, , , , uint256 totalUsed, , ,) = stake.totalStake(address(childToken));
        require(totalUsed == baseCap + memberCap2, "aggregate tracker counts both deposits");
        require(totalUsed > baseCap, "no community-wide aggregate cap remains");
    }

    function testBoostCapIgnoresPoolReserves() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        (uint256 capBefore,) = stake.boostStakeCap(address(childToken), memberId1);

        // A donation (or a flash swap) moves spot reserves without touching the principal ledger.
        pair.setReserves(1e24, 1);

        (uint256 capAfter,) = stake.boostStakeCap(address(childToken), memberId1);
        require(capBefore == capAfter, "spot reserves must not move the cap");
        require(stake.liquidityTokenAmount(address(childToken)) == 1000e18, "principal unchanged");
    }

    function testLiquidityPrincipalLedgerFollowsDepositAndWithdraw() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 1);
        require(stake.liquidityTokenAmount(address(childToken)) == 1000e18, "deposit grows the ledger");

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);
        phase.setPhase(3);
        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId1, type(uint256).max);
        require(stake.liquidityTokenAmount(address(childToken)) == 0, "withdraw shrinks the ledger");
    }

    function testSupplyBurnShrinksCapAndGrandfathersExistingBoost() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        (uint256 memberCap,) = stake.boostStakeCap(address(childToken), memberId1);
        require(memberCap > 0, "expected a positive member cap");

        vm().prank(owner1);
        childToken.approve(address(stake), memberCap);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), memberCap, 10, memberId1, type(uint256).max);

        // Burning supply halves `totalSupply / MAX_SUPPLY`, so `C` and the member cap halve.
        childToken.burn(childToken.totalSupply() / 2);

        (uint256 shrunkenMemberCap, uint256 memberUsed) = stake.boostStakeCap(address(childToken), memberId1);
        require(shrunkenMemberCap < memberCap, "member cap must shrink");
        require(memberUsed == memberCap, "existing boost is grandfathered");
        require(memberUsed > shrunkenMemberCap, "the old position now exceeds the new member cap");

        vm().prank(owner1);
        childToken.approve(address(stake), 1);
        vm().prank(owner1);
        vm().expectRevert(
            abi.encodeWithSelector(IStakeErrors.BoostCapExceeded.selector, address(childToken), memberId1, 1, 0)
        );
        stake.stakeBoost(address(childToken), 1, 10, memberId1, type(uint256).max);
    }

    function testMergePreservesAggregate() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        childToken.approve(address(stake), 100e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 100e18, 10, memberId1, type(uint256).max);

        (, , , , uint256 totalUsedBefore, ,,) = stake.totalStake(address(childToken));
        phase.setPhase(20);
        vm().prank(owner2);
        stake.mergeStake(address(childToken), memberId2, memberId1);
        (, , , , uint256 totalUsedAfter, ,,) = stake.totalStake(address(childToken));
        require(totalUsedBefore == totalUsedAfter, "merge preserves the aggregate");

        (uint256 targetCap, uint256 targetUsed) = stake.boostStakeCap(address(childToken), memberId1);
        require(targetUsed == 100e18, "target kept the merged boost");
        require(targetUsed <= targetCap, "target stays within its cap");
    }

    function testMergeWithoutBoostSucceedsWhenTargetIsAboveCap() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        (uint256 cap,) = stake.boostStakeCap(address(childToken), memberId1);
        vm().prank(owner1);
        childToken.approve(address(stake), cap);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), cap, 10, memberId1, type(uint256).max);

        childToken.burn(childToken.totalSupply() / 2);

        (uint256 shrunkCap, uint256 usedBefore) = stake.boostStakeCap(address(childToken), memberId1);
        require(usedBefore > shrunkCap, "target must be above its cap");

        phase.setPhase(20);
        vm().prank(owner2);
        stake.mergeStake(address(childToken), memberId2, memberId1);

        (uint256 capAfter, uint256 usedAfter) = stake.boostStakeCap(address(childToken), memberId1);
        require(usedAfter == usedBefore, "pure migration adds no boost");
        require(usedAfter > capAfter, "grandfather still covers the target");
    }

    function testMergeWithBoostSucceedsWithinTargetCap() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        vm().prank(owner1);
        childToken.approve(address(stake), 100e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 100e18, 10, memberId1, type(uint256).max);

        vm().prank(owner2);
        childToken.approve(address(stake), 100e18);
        vm().prank(owner2);
        stake.stakeBoost(address(childToken), 100e18, 10, memberId2, type(uint256).max);

        (, , , , uint256 totalUsedBefore, ,,) = stake.totalStake(address(childToken));

        phase.setPhase(20);
        vm().prank(owner2);
        stake.mergeStake(address(childToken), memberId2, memberId1);

        (uint256 targetCap, uint256 targetUsed) = stake.boostStakeCap(address(childToken), memberId1);
        (, , , , uint256 totalUsedAfter, ,,) = stake.totalStake(address(childToken));
        require(targetUsed == 200e18, "target kept both boosts");
        require(targetUsed <= targetCap, "target stays within its cap");
        require(totalUsedBefore == totalUsedAfter, "merge preserves the aggregate");
    }

    function testMergeWithBoostRevertsWhenTargetIsAboveCap() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        (uint256 cap,) = stake.boostStakeCap(address(childToken), memberId1);
        vm().prank(owner1);
        childToken.approve(address(stake), cap);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), cap, 10, memberId1, type(uint256).max);

        vm().prank(owner2);
        childToken.approve(address(stake), 100e18);
        vm().prank(owner2);
        stake.stakeBoost(address(childToken), 100e18, 10, memberId2, type(uint256).max);

        childToken.burn(childToken.totalSupply() / 2);

        uint256 round = phase.currentPhase();
        uint256 govPowerAfter = stake.govPower(address(childToken), round, memberId1)
            + stake.govPower(address(childToken), round, memberId2);
        uint256 principal = stake.liquidityTokenAmount(address(childToken));
        uint256 baseCap = ((principal * childToken.totalSupply()) / childToken.MAX_SUPPLY())
            * stake.LIQUIDITY_TOKEN_EQUIVALENCE_FACTOR() * BOOST_STAKE_SUPPLY_FACTOR;
        uint256 allowed = (baseCap * govPowerAfter / stake.totalGovPower(address(childToken), round))
            * BOOST_STAKE_MULTIPLIER;

        phase.setPhase(20);
        vm().prank(owner2);
        vm().expectRevert(
            abi.encodeWithSelector(
                IStakeErrors.BoostCapExceeded.selector,
                address(childToken),
                memberId1,
                cap + 100e18,
                allowed
            )
        );
        stake.mergeStake(address(childToken), memberId2, memberId1);

        (, uint256 usedAfterRevert) = stake.boostStakeCap(address(childToken), memberId1);
        require(usedAfterRevert == cap, "reverted merge leaves the target unchanged");
    }

    function testMergeIntoEmptyTargetAllowsOverCapBoost() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        (uint256 cap,) = stake.boostStakeCap(address(childToken), memberId1);
        vm().prank(owner1);
        childToken.approve(address(stake), cap);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), cap, 10, memberId1, type(uint256).max);

        childToken.burn(600000e18);

        phase.setPhase(20);
        vm().prank(owner1);
        stake.mergeStake(address(childToken), memberId1, memberId2);

        (uint256 targetCap, uint256 targetUsed) = stake.boostStakeCap(address(childToken), memberId2);
        require(targetUsed == cap, "empty target received the whole boost");
        require(targetUsed > targetCap, "target stays grandfathered above its cap");

        vm().prank(owner2);
        childToken.approve(address(stake), 1);
        vm().prank(owner2);
        vm().expectRevert(
            abi.encodeWithSelector(IStakeErrors.BoostCapExceeded.selector, address(childToken), memberId2, 1, 0)
        );
        stake.stakeBoost(address(childToken), 1, 10, memberId2, type(uint256).max);
    }

    function testMergeWithBoostRevertsWhenTargetHasLiquidityOnly() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        (uint256 cap,) = stake.boostStakeCap(address(childToken), memberId1);
        vm().prank(owner1);
        childToken.approve(address(stake), cap);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), cap, 10, memberId1, type(uint256).max);

        childToken.burn(600000e18);

        uint256 round = phase.currentPhase();
        uint256 govPowerAfter = stake.govPower(address(childToken), round, memberId1)
            + stake.govPower(address(childToken), round, memberId2);
        uint256 principal = stake.liquidityTokenAmount(address(childToken));
        uint256 baseCap = ((principal * childToken.totalSupply()) / childToken.MAX_SUPPLY())
            * stake.LIQUIDITY_TOKEN_EQUIVALENCE_FACTOR() * BOOST_STAKE_SUPPLY_FACTOR;
        uint256 allowed = (baseCap * govPowerAfter / stake.totalGovPower(address(childToken), round))
            * BOOST_STAKE_MULTIPLIER;

        phase.setPhase(20);
        vm().prank(owner1);
        vm().expectRevert(
            abi.encodeWithSelector(
                IStakeErrors.BoostCapExceeded.selector, address(childToken), memberId2, cap, allowed
            )
        );
        stake.mergeStake(address(childToken), memberId1, memberId2);

        (, uint256 targetUsed) = stake.boostStakeCap(address(childToken), memberId2);
        require(targetUsed == 0, "reverted merge leaves the target empty");
    }

    function testFirstGovPowerRoundRecordsTheStakingRound() external {
        phase.setPhase(7);

        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        (uint256 liquidityShares, , , , , , uint256 memberFirstRound) =
            stake.memberStake(address(childToken), memberId1);
        (uint256 totalLiquidityShares, , , , , , , uint256 communityFirstRound) =
            stake.totalStake(address(childToken));

        require(liquidityShares > 0, "Liquidity shares should be recorded");
        require(memberFirstRound == 7, "Member first governance power round should be the staking round");
        require(communityFirstRound == 7, "Community first governance power round should be the staking round");
        require(totalLiquidityShares == liquidityShares, "Community shares should match the single position");
    }

    function testFirstGovPowerRoundSurvivesTopUps() external {
        phase.setPhase(3);
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        phase.setPhase(9);
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        (, , , , , , uint256 memberFirstRound) = stake.memberStake(address(childToken), memberId1);
        (, , , , , , , uint256 communityFirstRound) = stake.totalStake(address(childToken));

        require(memberFirstRound == 3, "Top-up must not move the member's first round");
        require(communityFirstRound == 3, "Top-up must not move the community's first round");
    }

    function testFirstGovPowerRoundKeepsTheEarlierCommunityRound() external {
        phase.setPhase(2);
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        phase.setPhase(6);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        (, , , , , , uint256 member1FirstRound) = stake.memberStake(address(childToken), memberId1);
        (, , , , , , uint256 member2FirstRound) = stake.memberStake(address(childToken), memberId2);
        (, , , , , , , uint256 communityFirstRound) = stake.totalStake(address(childToken));

        require(member1FirstRound == 2, "First member keeps its own round");
        require(member2FirstRound == 6, "Second member records its own round");
        require(communityFirstRound == 2, "Community keeps the earliest round");
    }

    function testFirstGovPowerRoundResetsAfterFullWithdraw() external {
        phase.setPhase(2);
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 1);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);

        phase.setPhase(4);
        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId1, type(uint256).max);

        (, , , , , , uint256 afterWithdraw) = stake.memberStake(address(childToken), memberId1);
        require(afterWithdraw == 0, "Full withdraw clears the member's first round");

        phase.setPhase(8);
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 1);

        (, , , , , , uint256 afterRestake) = stake.memberStake(address(childToken), memberId1);
        (, , , , , , , uint256 communityFirstRound) = stake.totalStake(address(childToken));

        require(afterRestake == 8, "Re-stake records the new staking round");
        require(communityFirstRound == 2, "Community round is never reset");
    }

    function testFirstGovPowerRoundOnMergeIntoEmptyTarget() external {
        phase.setPhase(5);
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        phase.setPhase(16);
        vm().prank(owner1);
        stake.mergeStake(address(childToken), memberId1, memberId2);

        (, , , , , , uint256 sourceFirstRound) = stake.memberStake(address(childToken), memberId1);
        (, , , , , , uint256 targetFirstRound) = stake.memberStake(address(childToken), memberId2);

        require(sourceFirstRound == 0, "Merged source is cleared");
        require(targetFirstRound == 16, "Empty target records the merge round");
    }

    function testFirstGovPowerRoundOnMergeIntoFundedTarget() external {
        phase.setPhase(4);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 10);

        phase.setPhase(5);
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        phase.setPhase(16);
        vm().prank(owner1);
        stake.mergeStake(address(childToken), memberId1, memberId2);

        (, , , , , , uint256 targetFirstRound) = stake.memberStake(address(childToken), memberId2);
        require(targetFirstRound == 4, "Funded target keeps its earlier round");
    }

    function testFirstGovPowerRoundIgnoresBoostOnlyPositions() external {
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 10);

        phase.setPhase(3);
        vm().prank(owner1);
        childToken.approve(address(stake), 1e18);
        vm().prank(owner1);
        stake.stakeBoost(address(childToken), 1e18, 10, memberId1, type(uint256).max);

        (, , , , , , uint256 firstRound) = stake.memberStake(address(childToken), memberId1);
        require(firstRound == 1, "Boost stake must not move the member's first round");
    }

    function testCommunityFirstGovPowerRoundSurvivesEveryMemberLeaving() external {
        phase.setPhase(2);
        stakeAsOwner(owner1, memberId1, 1000e18, 1000e18, 1);

        vm().prank(owner1);
        stake.unstake(address(childToken), memberId1);
        phase.setPhase(4);
        vm().prank(owner1);
        stake.withdraw(address(childToken), memberId1, type(uint256).max);

        (uint256 totalLiquidityShares, , , , , , , uint256 communityFirstRound) =
            stake.totalStake(address(childToken));
        require(totalLiquidityShares == 0, "Community should have no shares left");
        require(communityFirstRound == 2, "Community round must survive an empty community");

        phase.setPhase(9);
        stakeAsOwner(owner2, memberId2, 1000e18, 1000e18, 1);

        (, , , , , , , uint256 afterRestake) = stake.totalStake(address(childToken));
        require(afterRestake == 2, "Community round must not be rewritten by a later position");
    }

    function testFirstGovPowerRoundIsZeroWithoutAnyStake() external view {
        (, , , , , , uint256 memberFirstRound) = stake.memberStake(address(childToken), memberId1);
        (, , , , , , , uint256 communityFirstRound) = stake.totalStake(address(childToken));

        require(memberFirstRound == 0, "Member without a position reports zero");
        require(communityFirstRound == 0, "Community without stake reports zero");
    }
}

/// Mock token that returns address(0) for parentTokenAddress
contract MockInvalidToken {
    function PARENT_TOKEN_ADDRESS() external pure returns (address) {
        return address(0);
    }
}

/// Mock token whose transfers report failure instead of reverting
contract FalseReturningToken {
    address private immutable _parentTokenAddress;

    constructor(address parentTokenAddress_) {
        _parentTokenAddress = parentTokenAddress_;
    }

    function PARENT_TOKEN_ADDRESS() external view returns (address) {
        return _parentTokenAddress;
    }

    function transferFrom(address, address, uint256) external pure returns (bool) {
        return false;
    }

    function transfer(address, uint256) external pure returns (bool) {
        return false;
    }

    function balanceOf(address) external pure returns (uint256) {
        return 0;
    }
}

/// Mock pair that returns 0 when minting LP
contract MockPairZeroMint {
    address public token0;
    address public token1;

    constructor(address token0_, address token1_) {
        token0 = token0_;
        token1 = token1_;
    }

    function getReserves() external view returns (uint112, uint112, uint32) {
        return (0, 0, uint32(block.timestamp));
    }

    function totalSupply() external pure returns (uint256) {
        return 0;
    }

    function mint(address) external pure returns (uint256) {
        return 0; // Always return 0 to trigger the error
    }
}

interface Vm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function prank(address) external;
    function expectEmit(bool, bool, bool, bool, address) external;
    function expectRevert(bytes4) external;
    function expectRevert(bytes calldata) external;
    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory logs);
}
