import time, json, eth_abi
from web3 import Web3
from eth_account import Account

RPC = 'https://ethereum-sepolia-rpc.publicnode.com'
w3 = Web3(Web3.HTTPProvider(RPC))

WALLET_A_KEY = '0xeb38fccb569cd51f8bd9d34ba5860dc210407902045ebda5080f5f103bca2f4d'
acct = Account.from_key(WALLET_A_KEY)

USDC_ADDR = '0xfa4ACe8BeEEAade73Cf68a1005F5f7a8fF04340C'
WETH_ADDR = '0x2E031771A9925aE61DC2b32c39887Ed3CDa47d83'
HOOK_ADDR = '0xEF6DC7A942D87681aE68C81EDA297b79B720aAC4'
ROUTER = '0x5B74ecfB35730aC8b0a51629590D0C21DE0D2594'

with open('/home/sparkout/Hook/contracts/out/PoolSwapTest.sol/PoolSwapTest.json') as f:
    router_abi = json.load(f)['abi']
with open('/home/sparkout/Hook/contracts/out/LootJarHook.sol/LootJarHook.json') as f:
    hook_abi = json.load(f)['abi']

router = w3.eth.contract(address=ROUTER, abi=router_abi)
hook = w3.eth.contract(address=HOOK_ADDR, abi=hook_abi)

tier_names = {0: 'Common', 1: 'Rare', 2: 'Epic', 3: 'Legendary'}

key = (WETH_ADDR, USDC_ADDR, 8388608, 60, HOOK_ADDR)
settings = (False, False)
hook_data = eth_abi.encode(['address'], [acct.address])

nonce = w3.eth.get_transaction_count(acct.address)

def send_tx(tx_func, gas_limit=350000):
    global nonce
    for attempt in range(5):
        try:
            base_fee = w3.eth.get_block('latest')['baseFeePerGas']
            tx = tx_func.build_transaction({
                'from': acct.address,
                'nonce': nonce,
                'gas': gas_limit,
                'maxFeePerGas': int(base_fee * 1.5 + w3.to_wei(2, 'gwei')),
                'maxPriorityFeePerGas': w3.to_wei(1.5, 'gwei'),
                'chainId': 11155111
            })
            signed = acct.sign_transaction(tx)
            tx_hash = w3.eth.send_raw_transaction(signed.raw_transaction)
            nonce += 1
            receipt = w3.eth.wait_for_transaction_receipt(tx_hash, timeout=120)
            if receipt.status != 1:
                raise Exception(f'Tx reverted: {tx_hash.hex()}')
            return receipt, tx_hash
        except Exception as e:
            print(f'Attempt {attempt+1} failed with error: {e}. Retrying...')
            time.sleep(3)
            nonce = w3.eth.get_transaction_count(acct.address)
    raise Exception('Failed to send tx after 5 attempts')

print(f'=== STARTING TEST RUN: WALLET A (No LP) ===')
print(f'Wallet Address: {acct.address}')
print(f'ETH Balance: {w3.eth.get_balance(acct.address)/1e18:.4f} ETH')

start_time = time.time()
milestone_20_time = None
milestone_20_swaps = None
epic_time = None
epic_swaps = None
history = []

round_num = 0
direction_usdc_to_weth = True

while True:
    round_num += 1
    t_round_start = time.time()
    
    # 1. Swap
    if direction_usdc_to_weth:
        # Swap 35 USDC -> WETH
        params = (False, -35000000, 1461446703485210103287273052203988822378723970341)
        swap_desc = '35 USDC -> WETH'
    else:
        # Swap 0.012 WETH -> USDC (~$36 notional at $3000/WETH)
        params = (True, -int(0.012 * 1e18), 4295128740)
        swap_desc = '0.012 WETH -> USDC'
    direction_usdc_to_weth = not direction_usdc_to_weth

    print(f'\n--- Round {round_num} [{time.time() - start_time:.1f}s elapsed] ---')
    print(f'Submitting swap: {swap_desc}...')
    swap_receipt, swap_hash = send_tx(router.functions.swap(key, params, settings, hook_data), gas_limit=1500000)
    swap_block = swap_receipt.blockNumber
    print(f'Swap mined in block {swap_block} (tx: {swap_hash.hex()[:18]}...)')

    # Get commitment ID
    next_id = hook.functions.nextCommitmentId().call()
    cid = next_id - 1
    commitment = hook.functions.rollCommitments(cid).call()
    commit_block = commitment[2]
    epic_threshold = commitment[3]
    print(f'Created Commitment #{cid} at block {commit_block} (Epic threshold: {epic_threshold})')

    # 2. Wait for next block
    while w3.eth.block_number <= commit_block:
        time.sleep(2)
    
    current_block = w3.eth.block_number
    print(f'Block advanced to {current_block} > {commit_block}. Claiming roll #{cid}...')

    # 3. Claim roll
    claim_receipt, claim_hash = send_tx(hook.functions.claimRoll(cid), gas_limit=300000)
    claim_block = claim_receipt.blockNumber

    # Decode claim event
    claim_logs = hook.events.GachaClaimed().process_receipt(claim_receipt)
    if claim_logs:
        ev = claim_logs[0]['args']
        roll = ev['roll']
        tier = ev['tier']
        payout = ev['payoutUsdc']
    else:
        roll = 0
        tier = 0
        payout = 0

    streak_data = hook.functions.userStreaks(acct.address).call()
    pity_pts = streak_data[2]
    tier_str = tier_names.get(tier, 'Unknown')
    history_entry = {
        'round': round_num,
        'swap_tx': swap_hash.hex(),
        'swap_block': swap_block,
        'claim_tx': claim_hash.hex(),
        'claim_block': claim_block,
        'roll': roll,
        'tier': tier_str,
        'tier_num': tier,
        'payout_usdc': payout,
        'pity_after': pity_pts,
        'epic_threshold': epic_threshold,
        'elapsed_sec': round(time.time() - start_time, 2)
    }
    history.append(history_entry)

    with open('/home/sparkout/Hook/contracts/wallet_a_results.json', 'w') as f:
        json.dump({
            'wallet': acct.address,
            'start_time': start_time,
            'elapsed_sec': time.time() - start_time,
            'milestone_20_time': milestone_20_time,
            'milestone_20_swaps': milestone_20_swaps,
            'epic_time': epic_time,
            'epic_swaps': epic_swaps,
            'rounds': history
        }, f, indent=2)

    print(f'Claim mined in block {claim_block} (tx: {claim_hash.hex()[:18]}...)')
    print(f'RESULT: Roll={roll} | Tier={tier_str} (Tier {tier}) | Pity Points: {pity_pts}/20')

    # Check 20 pity points milestone
    if pity_pts >= 20 and milestone_20_time is None:
        milestone_20_time = time.time() - start_time
        milestone_20_swaps = round_num
        print(f'\n🌟🌟🌟 MILESTONE 1 ACHIEVED: 20/20 PITY POINTS REACHED! 🌟🌟🌟')
        print(f'Time to 20 pity points: {milestone_20_time:.1f}s ({milestone_20_time/60:.2f} min)')
        print(f'Total swaps to 20 pity points: {milestone_20_swaps}\n')

    # Check Epic win
    if tier == 2 or tier == 3: # Epic or Legendary
        epic_time = time.time() - start_time
        epic_swaps = round_num
        win_type = 'EPIC' if tier == 2 else 'LEGENDARY'
        print(f'\n🎉🎉🎉 {win_type} WON! Roll={roll} crossing Epic threshold {epic_threshold}! 🎉🎉🎉')
        print(f'Total time to {win_type}: {epic_time:.1f}s ({epic_time/60:.2f} min)')
        print(f'Total swaps: {epic_swaps}')
        print(f'Pity points when won: {pity_pts}')
        
        # If user reached 20 pity, we are completely done!
        if milestone_20_time is not None:
            break
        else:
            print(f'Early {win_type} occurred before 20 pity points. Continuing to reach 20 pity...')

    # Safety stop
    if round_num >= 40:
        print('Reached maximum rounds limit (40). Stopping.')
        break

total_elapsed = time.time() - start_time
print(f'\n=== FINAL SUMMARY: WALLET A ===')
print(f'Total time: {total_elapsed:.1f}s ({total_elapsed/60:.2f} minutes)')
print(f'Total rounds/swaps: {round_num}')
if milestone_20_time:
    print(f'Milestone 1 (20 Pity Points): {milestone_20_time:.1f}s ({milestone_20_swaps} swaps)')
if epic_time:
    print(f'Milestone 2 (Epic Won): {epic_time:.1f}s ({epic_swaps} swaps)')
