import json
from web3 import Web3
from eth_account import Account

RPC = 'https://ethereum-sepolia-rpc.publicnode.com'
w3 = Web3(Web3.HTTPProvider(RPC))

DEPLOYER_KEY = '0xa8230e9b0023a71745c8cf4136308491be6a2455bbe91d3f77b4859ceb67043f'
acct = Account.from_key(DEPLOYER_KEY)

CUSTODY = '0x1d95e85f0b755a7AA25f697c38a120F133E5CcBd'

with open('/home/sparkout/Hook/contracts/out/LpPityLedger.sol/LpPityLedger.json') as f:
    ledger_json = json.load(f)
    ledger_abi = ledger_json['abi']
    ledger_bytecode = ledger_json['bytecode']['object']

with open('/home/sparkout/Hook/contracts/out/LootPositionCustody.sol/LootPositionCustody.json') as f:
    custody_abi = json.load(f)['abi']

custody = w3.eth.contract(address=CUSTODY, abi=custody_abi)

nonce = w3.eth.get_transaction_count(acct.address, 'pending')

def send_tx(tx_dict):
    global nonce
    base_fee = w3.eth.get_block('latest')['baseFeePerGas']
    tx_dict.update({
        'from': acct.address,
        'nonce': nonce,
        'maxFeePerGas': int(base_fee * 1.5 + w3.to_wei(3, 'gwei')),
        'maxPriorityFeePerGas': w3.to_wei(2, 'gwei'),
        'chainId': 11155111
    })
    signed = acct.sign_transaction(tx_dict)
    tx_hash = w3.eth.send_raw_transaction(signed.raw_transaction)
    nonce += 1
    receipt = w3.eth.wait_for_transaction_receipt(tx_hash, timeout=120)
    if receipt.status != 1:
        raise Exception(f'Tx failed: {tx_hash.hex()}')
    return receipt, tx_hash

print('1. Deploying LpPityLedger with 6M gas...')
ledger_factory = w3.eth.contract(abi=ledger_abi, bytecode=ledger_bytecode)
deploy_tx = ledger_factory.constructor(acct.address, CUSTODY).build_transaction({'gas': 6000000})
deploy_receipt, deploy_hash = send_tx(deploy_tx)
new_ledger_addr = deploy_receipt.contractAddress
print(f'New LpPityLedger deployed at: {new_ledger_addr}')

new_ledger = w3.eth.contract(address=new_ledger_addr, abi=ledger_abi)

print('2. Recovering accounting on custody...')
recover_tx = custody.functions.recoverAccounting(new_ledger_addr).build_transaction({'gas': 500000})
_, recover_hash = send_tx(recover_tx)
print(f'Recovered accounting (tx: {recover_hash.hex()})')

disabled = custody.functions.accountingDisabled().call()
print(f'Custody accountingDisabled is now: {disabled}')

print('3. Setting rates on new ledger...')
pools = [
    '0x24d8fc7d814c81289f57cff65d37618ce9f4f045a4a37bafb1e0ffcb766acae0',
    '0x9451d447e0e8356c88bba9e7cc0e82a19900e583f88664ee4954f4e79a827863',
    '0x8479fb97c11f80e55ef04fb925df4ed570b0228f9faba04f1268ff7f4df2c1e0'
]
for pid in pools:
    rate_tx = new_ledger.functions.setRate(pid, int(1e18)).build_transaction({'gas': 200000})
    send_tx(rate_tx)
    print(f'Set rate 1e18 for {pid}')

print('=== RECOVERY COMPLETE! ===')
