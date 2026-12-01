#!/usr/bin/env python3
"""
Deploy the complete fresh LootJar stack to Ethereum Sepolia.
Uses robust explicit gas limits and sequential confirmations.
"""

import os
import sys
import json
import time
import rlp
import eth_abi
from web3 import Web3

RPC_URL = "https://sepolia.gateway.tenderly.co"
CHAIN_ID = 11155111
DEPLOYER_PK = "0xa8230e9b0023a71745c8cf4136308491be6a2455bbe91d3f77b4859ceb67043f"

# Uniswap v4 periphery & tokens on Sepolia
POOL_MANAGER = Web3.to_checksum_address("0xE03A1074c86CFeDd5C142C4F04F1a1536e203543")
POSITION_MANAGER = Web3.to_checksum_address("0x429ba70129df741B2Ca2a85BC3A2a3328e5c09b4")
PERMIT2 = Web3.to_checksum_address("0x000000000022D473030F116dDEE9F6B43aC78BA3")
CREATE2_DEPLOYER = Web3.to_checksum_address("0x4e59b44847b379578588920cA78FbF26c0B4956C")
USDC = Web3.to_checksum_address("0xfa4ACe8BeEEAade73Cf68a1005F5f7a8fF04340C")
WETH = Web3.to_checksum_address("0x2E031771A9925aE61DC2b32c39887Ed3CDa47d83")
PEPE = Web3.to_checksum_address("0x95350dbD5768a19BC1EB06dead2b7f65cEa1Aa94")

DYNAMIC_FEE_FLAG = 0x800000  # 8388608
MIN_SWAP_RAW = 10000000       # 10 USDC
TJAR_THRESHOLD = 500000000    # 500 USDC
FLAGS = 0x2AC4
FLAG_MASK = 0x3FFF

w3 = Web3(Web3.HTTPProvider(RPC_URL))
deployer = w3.eth.account.from_key(DEPLOYER_PK).address
print(f"Deployer address: {deployer}")
balance = w3.eth.get_balance(deployer)
print(f"Deployer balance: {w3.from_wei(balance, 'ether')} ETH")
if balance < w3.to_wei(0.01, 'ether'):
    raise RuntimeError("Insufficient balance to deploy stack")

nonce = w3.eth.get_transaction_count(deployer, 'pending')
print(f"Initial nonce: {nonce}")

def send_tx(tx_dict, name):
    global nonce
    tx_dict['from'] = deployer
    tx_dict['nonce'] = nonce
    tx_dict['chainId'] = CHAIN_ID

    # EIP-1559 gas pricing
    base_fee = w3.eth.get_block('latest')['baseFeePerGas']
    max_priority = w3.to_wei(2, 'gwei')
    max_fee = int(base_fee * 1.5) + max_priority
    tx_dict['maxPriorityFeePerGas'] = max_priority
    tx_dict['maxFeePerGas'] = max_fee

    print(f"\n[Submitting {name}] nonce={nonce}, gas={tx_dict['gas']}...")
    signed = w3.eth.account.sign_transaction(tx_dict, DEPLOYER_PK)
    tx_hash = w3.eth.send_raw_transaction(signed.raw_transaction)
    print(f"-> Tx hash: {tx_hash.hex()}")

    receipt = w3.eth.wait_for_transaction_receipt(tx_hash, timeout=180)
    if receipt['status'] != 1:
        raise RuntimeError(f"Transaction {name} ({tx_hash.hex()}) failed with status 0!")
    print(f"-> Confirmed in block {receipt['blockNumber']} (gas used: {receipt['gasUsed']})")
    nonce += 1
    return receipt

def load_artifact(contract_name):
    # Search in contracts/out
    path = f"contracts/out/{contract_name}.sol/{contract_name}.json"
    if not os.path.exists(path):
        # try nested
        for root, dirs, files in os.walk("contracts/out"):
            if f"{contract_name}.json" in files:
                path = os.path.join(root, f"{contract_name}.json")
                break
    with open(path) as f:
        data = json.load(f)
    hex_code = data['bytecode']['object']
    if hex_code.startswith("0x"):
        hex_code = hex_code[2:]
    return bytes.fromhex(hex_code), data['abi']

# 1. Predict TokenJar address
sender_bytes = bytes.fromhex(deployer[2:])
token_jar_predicted = Web3.to_checksum_address(w3.keccak(rlp.encode([sender_bytes, nonce]))[-20:])
print(f"Predicted TokenJar: {token_jar_predicted}")

# 2. Mine Hook Salt
hook_bytecode, hook_abi = load_artifact("LootJarHook")
constructor_args = eth_abi.encode(
    ['address', 'address', 'address', 'address', 'uint128'],
    [POOL_MANAGER, token_jar_predicted, deployer, USDC, MIN_SWAP_RAW]
)
init_code = hook_bytecode + constructor_args
init_code_hash = w3.keccak(init_code)

print("Mining hook salt for flags 0x2AC4...")
hook_salt = None
hook_address = None
create2_deployer_bytes = bytes.fromhex(CREATE2_DEPLOYER[2:])

for salt in range(160444):
    salt_bytes = salt.to_bytes(32, 'big')
    data = b'\xff' + create2_deployer_bytes + salt_bytes + init_code_hash
    addr_int = int.from_bytes(w3.keccak(data)[-20:], 'big')
    if (addr_int & FLAG_MASK) == FLAGS:
        hook_address = Web3.to_checksum_address(addr_int.to_bytes(20, 'big'))
        hook_salt = salt_bytes
        print(f"Found Hook Salt: {salt} (0x{salt_bytes.hex()}) -> {hook_address}")
        break

if not hook_address:
    raise RuntimeError("Failed to mine hook salt within limit")

# Step 1: Deploy TokenJar
jar_bytecode, jar_abi = load_artifact("TokenJar")
jar_deploy_data = jar_bytecode + eth_abi.encode(['address'], [deployer])
receipt_jar = send_tx({'data': jar_deploy_data, 'gas': 3500000}, "Deploy TokenJar")
token_jar_addr = Web3.to_checksum_address(receipt_jar['contractAddress'])
if token_jar_addr != token_jar_predicted:
    raise RuntimeError(f"TokenJar address mismatch! Predicted: {token_jar_predicted}, Got: {token_jar_addr}")

# Step 2: Deploy LootJarHook via CREATE2 Deployer
create2_call_data = hook_salt + init_code
receipt_hook = send_tx({'to': CREATE2_DEPLOYER, 'data': create2_call_data, 'gas': 8000000}, "Deploy LootJarHook via CREATE2")
if len(w3.eth.get_code(hook_address)) == 0:
    raise RuntimeError(f"Hook not deployed at {hook_address}!")
print(f"Hook deployed successfully at {hook_address}")

# Step 3: Read SurchargeAccounting from Hook
hook_contract = w3.eth.contract(address=hook_address, abi=hook_abi)
surcharge_accounting_addr = Web3.to_checksum_address(hook_contract.functions.surchargeAccounting().call())
print(f"SurchargeAccounting instantiated by Hook: {surcharge_accounting_addr}")

# Step 4: Deploy ExchangeReleaser
releaser_bytecode, releaser_abi = load_artifact("ExchangeReleaser")
releaser_args = eth_abi.encode(
    ['address', 'address', 'address', 'uint256'],
    [token_jar_addr, USDC, hook_address, TJAR_THRESHOLD]
)
receipt_releaser = send_tx({'data': releaser_bytecode + releaser_args, 'gas': 2500000}, "Deploy ExchangeReleaser")
exchange_releaser_addr = Web3.to_checksum_address(receipt_releaser['contractAddress'])
print(f"ExchangeReleaser deployed at: {exchange_releaser_addr}")

# Step 5: Bind jar.setReleaser
jar_contract = w3.eth.contract(address=token_jar_addr, abi=jar_abi)
set_rel_data = jar_contract.encode_abi('setReleaser', [exchange_releaser_addr])
send_tx({'to': token_jar_addr, 'data': bytes.fromhex(set_rel_data[2:]), 'gas': 200000}, "TokenJar.setReleaser")

# Step 6: Deploy LootPositionCustody
custody_bytecode, custody_abi = load_artifact("LootPositionCustody")
custody_args = eth_abi.encode(
    ['address', 'address', 'address', 'address'],
    [POOL_MANAGER, POSITION_MANAGER, PERMIT2, hook_address]
)
receipt_custody = send_tx({'data': custody_bytecode + custody_args, 'gas': 3500000}, "Deploy LootPositionCustody")
custody_addr = Web3.to_checksum_address(receipt_custody['contractAddress'])
print(f"LootPositionCustody deployed at: {custody_addr}")

# Step 7: Deploy LpPityLedger
ledger_bytecode, ledger_abi = load_artifact("LpPityLedger")
ledger_args = eth_abi.encode(['address', 'address'], [deployer, custody_addr])
receipt_ledger = send_tx({'data': ledger_bytecode + ledger_args, 'gas': 2500000}, "Deploy LpPityLedger")
ledger_addr = Web3.to_checksum_address(receipt_ledger['contractAddress'])
print(f"LpPityLedger deployed at: {ledger_addr}")

# Step 8: Deploy LpPityValuator
valuator_bytecode, valuator_abi = load_artifact("LpPityValuator")
valuator_args = eth_abi.encode(['address', 'address'], [POOL_MANAGER, hook_address])
receipt_valuator = send_tx({'data': valuator_bytecode + valuator_args, 'gas': 2500000}, "Deploy LpPityValuator")
valuator_addr = Web3.to_checksum_address(receipt_valuator['contractAddress'])
print(f"LpPityValuator deployed at: {valuator_addr}")

# Step 9: Configure custody
custody_contract = w3.eth.contract(address=custody_addr, abi=custody_abi)
config_data = custody_contract.encode_abi('configure', [ledger_addr, valuator_addr])
send_tx({'to': custody_addr, 'data': bytes.fromhex(config_data[2:]), 'gas': 300000}, "Custody.configure")

# Step 10: Set custody on Hook
set_cust_data = hook_contract.encode_abi('setPityCustody', [custody_addr])
send_tx({'to': hook_address, 'data': bytes.fromhex(set_cust_data[2:]), 'gas': 200000}, "Hook.setPityCustody")

# Step 11: Deploy JudgeJitProbe
probe_bytecode, probe_abi = load_artifact("JudgeJitProbe")
probe_args = eth_abi.encode(['address'], [custody_addr])
receipt_probe = send_tx({'data': probe_bytecode + probe_args, 'gas': 1500000}, "Deploy JudgeJitProbe")
probe_addr = Web3.to_checksum_address(receipt_probe['contractAddress'])
print(f"JudgeJitProbe deployed at: {probe_addr}")

# Step 12: Deploy DecayMathHelper
helper_bytecode, helper_abi = load_artifact("DecayMathHelper")
receipt_helper = send_tx({'data': helper_bytecode, 'gas': 1500000}, "Deploy DecayMathHelper")
helper_addr = Web3.to_checksum_address(receipt_helper['contractAddress'])
print(f"DecayMathHelper deployed at: {helper_addr}")

# Step 13: Authorize canonical WETH/USDC pool on Hook
canonical_key = (
    WETH,              # currency0
    USDC,              # currency1
    DYNAMIC_FEE_FLAG,  # fee
    60,                # tickSpacing
    hook_address       # hooks
)

# PoolId = keccak256(abi.encode(PoolKey))
encoded_canonical_key = eth_abi.encode(
    ['address', 'address', 'uint24', 'int24', 'address'],
    list(canonical_key)
)
canonical_pool_id = w3.keccak(encoded_canonical_key).hex()
print(f"Canonical Pool ID: 0x{canonical_pool_id}")

auth_data = hook_contract.encode_abi('authorizePool', [canonical_key, deployer, 0, 1])
send_tx({'to': hook_address, 'data': bytes.fromhex(auth_data[2:]), 'gas': 350000}, "Hook.authorizePool(WETH/USDC, lockBlocks=1)")

# Step 14: Set Pricing for Canonical Pool (Direct USD, baseToken=USDC)
empty_key = (
    "0x0000000000000000000000000000000000000000",
    "0x0000000000000000000000000000000000000000",
    0, 0,
    "0x0000000000000000000000000000000000000000"
)
set_pricing_data = hook_contract.encode_abi('setPoolPricing', [canonical_key, 1, 0, empty_key, USDC])
send_tx({'to': hook_address, 'data': bytes.fromhex(set_pricing_data[2:]), 'gas': 300000}, "Hook.setPoolPricing(WETH/USDC, Direct USD)")

# Step 15: Initialize Pool on PoolManager
with open("contracts/out/IPoolManager.sol/IPoolManager.json") as f:
    pm_artifact = json.load(f)
pm_contract = w3.eth.contract(address=POOL_MANAGER, abi=pm_artifact['abi'])
sqrt_price_x96 = 4339505179874731053635289  # ~$3,000 / ETH
init_pool_data = pm_contract.encode_abi('initialize', [canonical_key, sqrt_price_x96])
send_tx({'to': POOL_MANAGER, 'data': bytes.fromhex(init_pool_data[2:]), 'gas': 500000}, "PoolManager.initialize(WETH/USDC)")

# Step 16: Configure LP pity rate on LpPityLedger (1e18 = 1 pt/$)
ledger_contract = w3.eth.contract(address=ledger_addr, abi=ledger_abi)
set_rate_data = ledger_contract.encode_abi('setRate', [bytes.fromhex(canonical_pool_id), 10**18])
send_tx({'to': ledger_addr, 'data': bytes.fromhex(set_rate_data[2:]), 'gas': 200000}, "LpPityLedger.setRate(canonicalPool, 1e18)")

print("\n==========================================")
print("ALL PROTOCOL CONTRACTS DEPLOYED & CONFIGURED SUCCESSFULLY!")
print("==========================================")
summary = {
    "tokenJar": token_jar_addr,
    "hook": hook_address,
    "surchargeAccounting": surcharge_accounting_addr,
    "exchangeReleaser": exchange_releaser_addr,
    "custody": custody_addr,
    "lpPityLedger": ledger_addr,
    "lpPityValuator": valuator_addr,
    "jitProbe": probe_addr,
    "decayMathHelper": helper_addr,
    "canonicalPoolId": f"0x{canonical_pool_id}",
    "deploymentBlock": receipt_custody['blockNumber']
}
print(json.dumps(summary, indent=2))

with open("contracts/deployed_addresses.json", "w") as f:
    json.dump(summary, f, indent=2)

print("\nSaved deployed addresses to contracts/deployed_addresses.json")
