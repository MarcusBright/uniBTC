// SPDX-License-Identifier: MIT
pragma solidity ^0.8.17;

import {Test, console} from "forge-std/Test.sol";
import {Airdrop} from "../src/Airdrop.sol";
import {uniBTC} from "../mock/uniBTC.sol";
import {
    TransparentUpgradeableProxy,
    ITransparentUpgradeableProxy
} from "@openzeppelin/contracts/proxy/transparent/TransparentUpgradeableProxy.sol";
import {ProxyAdmin} from "@openzeppelin/contracts/proxy/transparent/ProxyAdmin.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

contract AirdropTest is Test {
    Airdrop public airdrop;
    uniBTC public unibtc;
    ProxyAdmin public proxyAdmin;
    Account public Owner = makeAccount("owner");

    uint32 private activationDelay = 1 days;
    uint32 private validDuration = 30 days;

    bytes32 private merkleRoot;

    receive() external payable {
        // Fallback function to receive ether
    }

    function setUp() public {
        uniBTC unibtcImp = new uniBTC();
        Airdrop airdropImp = new Airdrop();
        ProxyAdmin _proxyAdmin = new ProxyAdmin();
        proxyAdmin = _proxyAdmin;

        merkleRoot = keccak256(bytes.concat(keccak256(abi.encode(msg.sender, 1000))));

        proxyAdmin.transferOwnership(Owner.addr);
        TransparentUpgradeableProxy airdropProxy = new TransparentUpgradeableProxy(
            address(airdropImp),
            address(proxyAdmin),
            abi.encodeWithSelector(Airdrop.initialize.selector, activationDelay, Owner.addr)
        );

        TransparentUpgradeableProxy uniBTCProxy = new TransparentUpgradeableProxy(
            address(unibtcImp),
            address(proxyAdmin),
            abi.encodeWithSelector(uniBTC.initialize.selector, Owner.addr, Owner.addr, new address[](0))
        );
        airdrop = Airdrop(payable(airdropProxy));
        vm.startPrank(Owner.addr);
        airdrop.grantRole(airdrop.OPERATOR_ROLE(), Owner.addr);
        vm.stopPrank();
        unibtc = uniBTC(address(uniBTCProxy));
        // Deal tokens to airdrop contract for distribution
        deal(address(airdrop), 1 ether);
    }

    //forge test test/Airdrop.t.sol --match-test testInitialize
    function testInitialize() public view {
        assertEq(airdrop.activationDelay(), activationDelay);
        assertEq(airdrop.epochAdded(), 0);
    }

    //forge test test/Airdrop.t.sol --match-test testSubmitMerkleRoot
    function testSubmitMerkleRoot() public {
        vm.prank(Owner.addr);
        airdrop.submitRoot(merkleRoot, validDuration, address(0), 1);
        Airdrop.Dist memory distribution = airdrop.getRoot(1);
        assertEq(distribution.root, merkleRoot);
        assertEq(distribution.duration, validDuration);
        assertEq(distribution.disabled, false);
    }

    //forge test test/Airdrop.t.sol --match-test testClaim
    function testClaim() public {
        // Submit merkle root and wait for activation
        vm.prank(Owner.addr);
        airdrop.submitRoot(merkleRoot, validDuration, address(0), 1);
        vm.warp(block.timestamp + activationDelay);

        // Calculate leaf using the same method as in contract
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(address(this), 1000))));

        // Use this leaf as merkleRoot (simplified Merkle tree)
        merkleRoot = leaf;
        vm.prank(Owner.addr);
        airdrop.updateRoot(merkleRoot, 1);

        // Create empty proof (since we use leaf as root directly)
        bytes32[] memory proof = new bytes32[](0);

        uint256 _beforeBalance = address(this).balance;
        vm.expectRevert(bytes("USR006"));
        // Execute claim failed
        airdrop.claim(1000, proof, 0);

        // Execute claim
        airdrop.claim(1000, proof, 1);

        assertEq(address(this).balance, _beforeBalance + 1000);

        // Verify claim success using updated function
        address[] memory users = new address[](1);
        users[0] = address(this);
        bool[] memory claims = airdrop.hasClaimed(1, users);
        assertTrue(claims[0]);
    }

    //forge test test/Airdrop.t.sol --match-test testUpdateRoot
    function testUpdateRoot() public {
        // Submit initial merkle root
        vm.prank(Owner.addr);
        airdrop.submitRoot(merkleRoot, validDuration, address(0), 1);

        // Update to new merkle root
        bytes32 newMerkleRoot = keccak256(bytes.concat(keccak256(abi.encode(address(this), 2000))));
        vm.prank(Owner.addr);
        airdrop.updateRoot(newMerkleRoot, 1);

        Airdrop.Dist memory distribution = airdrop.getRoot(1);
        assertEq(distribution.root, newMerkleRoot);
        vm.prank(Owner.addr);
        vm.expectRevert(bytes("USR002"));
        airdrop.updateRoot(newMerkleRoot, 2);
    }

    //forge test test/Airdrop.t.sol --match-test testClaimWithERC20
    function testClaimWithERC20() public {
        // Submit merkle root and wait for activation
        vm.prank(Owner.addr);
        airdrop.submitRoot(merkleRoot, validDuration, address(unibtc), 1);
        vm.warp(block.timestamp + activationDelay);

        // Calculate leaf using the same method as in contract
        bytes32 leaf = keccak256(bytes.concat(keccak256(abi.encode(address(this), 1000))));

        // Use this leaf as merkleRoot (simplified Merkle tree)
        merkleRoot = leaf;
        vm.startPrank(Owner.addr);
        airdrop.updateRoot(merkleRoot, 1);
        unibtc.mint(address(airdrop), 1000000000); // Mint some uniBTC to the test contract for claiming
        vm.stopPrank();

        // Create empty proof (since we use leaf as root directly)
        bytes32[] memory proof = new bytes32[](0);

        uint256 _beforeBalance = unibtc.balanceOf(address(this));

        // Execute claim
        airdrop.claim(1000, proof, 1);

        assertEq(unibtc.balanceOf(address(this)), _beforeBalance + 1000);
    }
}

/*
AIRDROP_ADDRESS=0x... USER_ADDRESS=0x... AMOUNT=1000 \
PROOF='0x...,0x...' EPOCH=1 \
forge test --match-contract AirdropForkTest --fork-url "$RPC_URL" -vv
 */
contract AirdropForkTest is Test {
    // PROOF is a comma-separated list of bytes32 values; omit it for an empty proof.
    // forge test --match-contract AirdropForkTest --fork-url "$RPC_URL" -vv
    function testForkClaim() public {
        if (!vm.envExists("AIRDROP_ADDRESS")) {
            vm.skip(true, "Set AIRDROP_ADDRESS to run the fork claim test");
        }

        address airdropAddress = vm.envAddress("AIRDROP_ADDRESS");
        address user = vm.envAddress("USER_ADDRESS");
        uint256 amount = vm.envUint("AMOUNT");
        uint256 epoch = vm.envUint("EPOCH");
        bytes32[] memory proof = vm.envOr("PROOF", ",", new bytes32[](0));

        assertGt(airdropAddress.code.length, 0, "Airdrop contract is missing from the fork");
        Airdrop forkAirdrop = Airdrop(payable(airdropAddress));
        Airdrop.Dist memory distribution = forkAirdrop.getRoot(epoch);

        address[] memory users = new address[](1);
        users[0] = user;
        assertFalse(forkAirdrop.hasClaimed(epoch, users)[0], "User already claimed this epoch");

        uint256 balanceBefore =
            distribution.token == address(0) ? user.balance : IERC20(distribution.token).balanceOf(user);

        vm.prank(user);
        forkAirdrop.claim(amount, proof, epoch);

        assertTrue(forkAirdrop.hasClaimed(epoch, users)[0], "Claim was not recorded");
        uint256 balanceAfter =
            distribution.token == address(0) ? user.balance : IERC20(distribution.token).balanceOf(user);
        assertEq(balanceAfter, balanceBefore + amount, "Claimed balance mismatch");
    }
}
