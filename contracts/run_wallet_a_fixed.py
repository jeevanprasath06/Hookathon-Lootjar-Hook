import time, json, os, eth_abi, warnings
from web3 import Web3
from eth_account import Account

warnings.filterwarnings('ignore')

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

# Exact input 35 USDC -> WETH
params = (False, -35000000, 1461446703485210103287273052203988822378723970341)

def send_tx(tx_func, gas_limit=1500000):
    for attempt in range(5):
        try:
            curr_nonce = w3.eth.get_transaction_count(acct.address, 'pending')
            base_fee = w3.eth.get_block('latest')['baseFeePerGas']
            tx = tx_func.build_transaction({
                'from': acct.address,
                'nonce': curr_nonce,
                'gas': gas_limit,
                'maxFeePerGas': int(base_fee * 1.5 + w3.to_wei(2, 'gwei')),
                'maxPriorityFeePerGas': w3.to_wei(1.5, 'gwei'),
                'chainId': 11155111
            })
            signed = acct.sign_transaction(tx)
            tx_hash = w3.eth.send_raw_transaction(signed.raw_transaction)
            receipt = w3.eth.wait_for_transaction_receipt(tx_hash, timeout=120)
            if receipt.status != 1:
                raise Exception(f'Tx reverted: {tx_hash.hex()}')
            return receipt, tx_hash
        except Exception as e:
            print(f'Attempt {attempt+1} failed: {e}. Retrying in 4s...')
            time.sleep(4)
    raise Exception('Failed to send tx after 5 attempts')

print(f'=== STARTING TEST RUN: WALLET A (No LP) ===')
print(f'Wallet Address: {acct.address}')
print(f'ETH Balance: {w3.eth.get_balance(acct.address)/1e18:.4f} ETH')

# Load existing history if available
results_path = '/home/sparkout/Hook/contracts/wallet_a_results.json'
if os.path.exists(results_path):
    with open(results_path) as f:
        prev = json.load(f)
    history = prev.get('rounds', [])
    start_time = prev.get('start_time', time.time())
    milestone_20_time = prev.get('milestone_20_time_sec', None)
    milestone_20_swaps = prev.get('milestone_20_swaps', None)
    epic_time = prev.get('epic_time_sec', None)
    epic_swaps = prev.get('epic_swaps', None)
    print(f'Resuming from prior run: {len(history)} rounds loaded, epic_swaps={epic_swaps}, epic_time={epic_time}')
else:
    history = []
    start_time = time.time()
    milestone_20_time = None
    milestone_20_swaps = None
    epic_time = None
    epic_swaps = None

# Check current on-chain streak & pity
initial_streak = hook.functions.userStreaks(acct.address).call()
current_pity = initial_streak[2]
current_rolls = initial_streak[3]
print(f'Initial on-chain status: Pity={current_pity}/20, Rolls={current_rolls}')

round_num = current_rolls

while True:
    round_num += 1
    t_round_start = time.time()

    print(f'\n--- Round {round_num} [{time.time() - start_time:.1f}s elapsed] (Current Pity: {current_pity}/20) ---')
    print('Submitting swap: 35 USDC -> WETH...')
    swap_receipt, swap_hash = send_tx(router.functions.swap(key, params, settings, hook_data), gas_limit=1500000)
    swap_block = swap_receipt.blockNumber
    print(f'Swap mined in block {swap_block} (tx: {swap_hash.hex()[:18]}...)')

    # Extract commitment details from swap events
    commit_events = hook.events.GachaCommitted().process_receipt(swap_receipt)
    if not commit_events:
        print('Warning: GachaCommitted event not found in swap receipt!')
        cid = hook.functions.nextCommitmentId().call() - 1
        epic_threshold = 8990
    else:
        cid = commit_events[0]['args']['commitmentId']
        epic_threshold = commit_events[0]['args']['epicThreshold']
    
    print(f'Created Commitment #{cid} at block {swap_block} (Epic threshold: {epic_threshold})')

    # Wait for next block
    print(f'Waiting for block > {swap_block} to claim roll #{cid}...')
    while w3.eth.block_number <= swap_block:
        time.sleep(2)
    
    current_block = w3.eth.block_number
    print(f'Block advanced to {current_block}. Submitting claim for roll #{cid}...')

    # Claim roll
    claim_receipt, claim_hash = send_tx(hook.functions.claimRoll(cid), gas_limit=400000)
    claim_block = claim_receipt.blockNumber

    # Decode claim & rolled events
    rolled_events = hook.events.GachaRolled().process_receipt(claim_receipt)
    if rolled_events:
        r_args = rolled_events[0]['args']
        roll = r_args['roll']
        tier = r_args['tier']
        payout = r_args['payoutUsdc']
        streak = r_args['streak']
        current_pity = r_args['pity']
    else:
        roll = 0
        tier = 0
        payout = 0
        streak = 0
        current_pity = hook.functions.userStreaks(acct.address).call()[2]

    tier_str = tier_names.get(tier, 'Unknown')
    print(f'Claim mined in block {claim_block} (tx: {claim_hash.hex()[:18]}...)')
    print(f'RESULT: Roll={roll} | Tier={tier_str} (Tier {tier}) | Pity Points: {current_pity}/20 | Streak: {streak}')

    entry = {
        'round': round_num,
        'swap_tx': swap_hash.hex(),
        'swap_block': swap_block,
        'claim_tx': claim_hash.hex(),
        'claim_block': claim_block,
        'commitment_id': cid,
        'epic_threshold': epic_threshold,
        'roll': roll,
        'tier': tier_str,
        'tier_num': tier,
        'payout_usdc': payout,
        'pity_after': current_pity,
        'streak': streak,
        'elapsed_sec': round(time.time() - start_time, 2)
    }
    history.append(entry)

    # Check 20 pity points milestone
    if current_pity >= 20 and milestone_20_time is None:
        milestone_20_time = time.time() - start_time
        milestone_20_swaps = round_num
        print(f'\n🌟🌟🌟 MILESTONE 1 ACHIEVED: 20/20 PITY POINTS REACHED! 🌟🌟🌟')
        print(f'Time to 20 pity points: {milestone_20_time:.1f}s ({milestone_20_time/60:.2f} min)')
        print(f'Total swaps to 20 pity points: {milestone_20_swaps}\n')

    # Check Epic/Legendary win
    if tier == 2 or tier == 3:
        win_type = 'EPIC' if tier == 2 else 'LEGENDARY'
        if epic_time is None:
            epic_time = time.time() - start_time
            epic_swaps = round_num
            print(f'\n🎉🎉🎉 {win_type} WON! Roll={roll} (Threshold: {epic_threshold}) 🎉🎉🎉')
            print(f'Time to {win_type}: {epic_time:.1f}s ({epic_time/60:.2f} min)')
            print(f'Swaps to {win_type}: {epic_swaps}\n')

    # Save state
    with open('/home/sparkout/Hook/contracts/wallet_a_results.json', 'w') as f:
        json.dump({
            'wallet': acct.address,
            'start_time': start_time,
            'elapsed_sec': round(time.time() - start_time, 2),
            'milestone_20_time_sec': milestone_20_time,
            'milestone_20_swaps': milestone_20_swaps,
            'epic_time_sec': epic_time,
            'epic_swaps': epic_swaps,
            'final_pity': current_pity,
            'rounds': history
        }, f, indent=2)

    # Stop condition: reached 20 pity AND rolled an Epic/Legendary
    if milestone_20_time is not None and epic_time is not None:
        print('\n🎯 BOTH GOALS COMPLETED (20 Pity Points AND Epic won)! Stopping test.')
        break

    if round_num >= 45:
        print('Reached round limit (45). Stopping.')
        break

total_elapsed = time.time() - start_time
print(f'\n======================================================')
print(f'=== SUMMARY OF TEST RUN: WALLET A ===')
print(f'Total time: {total_elapsed:.1f}s ({total_elapsed/60:.2f} minutes)')
print(f'Total swaps executed: {len(history)}')
if milestone_20_time:
    print(f'Milestone 1 (20 Pity Points): {milestone_20_time:.1f}s ({milestone_20_swaps} swaps)')
else:
    print(f'Milestone 1: Not reached (ended at {current_pity}/20 pity points)')
if epic_time:
    print(f'Milestone 2 (Epic Won): {epic_time:.1f}s ({epic_swaps} swaps)')
else:
    print('Milestone 2: No Epic won during test.')
print(f'======================================================\n')
