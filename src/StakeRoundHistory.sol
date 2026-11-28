// SPDX-License-Identifier: MIT
pragma solidity =0.8.37;

import {RoundHistoryUint256} from "@libs/RoundHistoryUint256.sol";

// Load-bearing: This field order keeps Stake's history mappings at their original storage slots.
struct StakeRoundHistoryState {
    // tokenAddress => cumulative governance power added, by round
    mapping(address => RoundHistoryUint256.History) totalGovPowerAddedHistory;
    // tokenAddress => cumulative governance power removed, by round
    mapping(address => RoundHistoryUint256.History) totalGovPowerRemovedHistory;
    // tokenAddress => cumulative active boost shares added, by round
    mapping(address => RoundHistoryUint256.History) totalValidBoostSharesAddedHistory;
    // tokenAddress => cumulative active boost shares removed, by round
    mapping(address => RoundHistoryUint256.History) totalValidBoostSharesRemovedHistory;
    // tokenAddress => memberId => governance power history
    mapping(address => mapping(uint256 => RoundHistoryUint256.History)) govPowerByMemberId;
    // tokenAddress => memberId => active boost share history
    mapping(address => mapping(uint256 => RoundHistoryUint256.History)) validBoostSharesByMemberId;
}

library StakeRoundHistory {
    using RoundHistoryUint256 for RoundHistoryUint256.History;

    function addGovPower(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256 govPowerAdded
    ) internal {
        self.totalGovPowerAddedHistory[tokenAddress].increase(round, govPowerAdded);
        self.govPowerByMemberId[tokenAddress][memberId].increase(round, govPowerAdded);
    }

    function addBoostShares(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256 boostSharesAdded
    ) internal {
        self.validBoostSharesByMemberId[tokenAddress][memberId].increase(round, boostSharesAdded);
        self.totalValidBoostSharesAddedHistory[tokenAddress].increase(round, boostSharesAdded);
    }

    function recordUnlock(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256 govPowerRemoved,
        uint256 boostSharesRemoved
    ) internal {
        removeGovPower(self, tokenAddress, round, memberId, govPowerRemoved);
        if (boostSharesRemoved > 0) {
            self.validBoostSharesByMemberId[tokenAddress][memberId].decrease(round, boostSharesRemoved);
            self.totalValidBoostSharesRemovedHistory[tokenAddress].increase(round, boostSharesRemoved);
        }
    }

    function recordMerge(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round,
        uint256 sourceMemberId,
        uint256 targetMemberId,
        uint256 prevSourceGovPower,
        uint256 targetGovPowerAdded,
        uint256 boostSharesMerged
    ) internal {
        if (prevSourceGovPower > 0) {
            removeGovPower(self, tokenAddress, round, sourceMemberId, prevSourceGovPower);
        }
        if (targetGovPowerAdded > 0) {
            addGovPower(self, tokenAddress, round, targetMemberId, targetGovPowerAdded);
        }
        if (boostSharesMerged > 0) {
            self.validBoostSharesByMemberId[tokenAddress][sourceMemberId].decrease(round, boostSharesMerged);
            self.validBoostSharesByMemberId[tokenAddress][targetMemberId].increase(round, boostSharesMerged);
        }
    }

    function govPower(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round,
        uint256 memberId
    ) internal view returns (uint256) {
        return self.govPowerByMemberId[tokenAddress][memberId].value(round);
    }

    function totalGovPower(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round
    ) internal view returns (uint256) {
        return totalGovPowerAdded(self, tokenAddress, round) - totalGovPowerRemoved(self, tokenAddress, round);
    }

    function totalGovPowerAdded(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round
    ) internal view returns (uint256) {
        return self.totalGovPowerAddedHistory[tokenAddress].value(round);
    }

    function totalGovPowerRemoved(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round
    ) internal view returns (uint256) {
        return self.totalGovPowerRemovedHistory[tokenAddress].value(round);
    }

    function validBoostShares(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round,
        uint256 memberId
    ) internal view returns (uint256) {
        return self.validBoostSharesByMemberId[tokenAddress][memberId].value(round);
    }

    function totalValidBoostShares(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round
    ) internal view returns (uint256) {
        return totalValidBoostSharesAdded(self, tokenAddress, round)
            - totalValidBoostSharesRemoved(self, tokenAddress, round);
    }

    function totalValidBoostSharesAdded(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round
    ) internal view returns (uint256) {
        return self.totalValidBoostSharesAddedHistory[tokenAddress].value(round);
    }

    function totalValidBoostSharesRemoved(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round
    ) internal view returns (uint256) {
        return self.totalValidBoostSharesRemovedHistory[tokenAddress].value(round);
    }

    function removeGovPower(
        StakeRoundHistoryState storage self,
        address tokenAddress,
        uint256 round,
        uint256 memberId,
        uint256 govPowerRemoved
    ) private {
        self.totalGovPowerRemovedHistory[tokenAddress].increase(round, govPowerRemoved);
        self.govPowerByMemberId[tokenAddress][memberId].decrease(round, govPowerRemoved);
    }
}
