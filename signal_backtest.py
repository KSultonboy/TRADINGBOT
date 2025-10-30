import pandas as pd
import numpy as np
import matplotlib.pyplot as plt
import json

def load_config(filepath="config.json"):
    """Loads configuration from a JSON file."""
    with open(filepath, 'r') as f:
        return json.load(f)

def run_backtest(data, config):
    """
    A bar-by-bar backtester that mirrors the MQL5 EA's logic.
    """
    # --- Indicator Calculations (using pandas-ta style for accuracy) ---
    data['ema_fast'] = data['close'].ewm(span=config['ema_fast'], adjust=False).mean()
    data['ema_slow'] = data['close'].ewm(span=config['ema_slow'], adjust=False).mean()

    # ATR
    tr = pd.DataFrame(data['high'] - data['low'])
    tr['h_pc'] = abs(data['high'] - data['close'].shift())
    tr['l_pc'] = abs(data['low'] - data['close'].shift())
    tr = tr.max(axis=1)
    data['atr'] = tr.ewm(alpha=1/config['atr_period'], adjust=False).mean()

    # ADX
    plus_dm = (data['high'] - data['high'].shift()).clip(lower=0)
    minus_dm = (data['low'].shift() - data['low']).clip(lower=0)
    plus_di = 100 * (plus_dm.ewm(alpha=1/config['adx_period'], adjust=False).mean() / data['atr'])
    minus_di = 100 * (minus_dm.ewm(alpha=1/config['adx_period'], adjust=False).mean() / data['atr'])
    dx = 100 * abs(plus_di - minus_di) / (plus_di + minus_di)
    data['adx'] = dx.ewm(alpha=1/config['adx_period'], adjust=False).mean()

    # RSI
    delta = data['close'].diff()
    gain = delta.clip(lower=0).ewm(alpha=1/14, adjust=False).mean()
    loss = (-delta.clip(upper=0)).ewm(alpha=1/14, adjust=False).mean()
    rs = gain / loss
    data['rsi'] = 100 - (100 / (1 + rs))

    # --- Higher Timeframe Indicators ---
    data_h1 = data.resample('1h').agg({'open': 'first', 'high': 'max', 'low': 'min', 'close': 'last'}).dropna()
    data['ema_fast_h1'] = data_h1['close'].ewm(span=config['ema_fast'], adjust=False).mean().reindex(data.index, method='ffill')
    data['ema_slow_h1'] = data_h1['close'].ewm(span=config['ema_slow'], adjust=False).mean().reindex(data.index, method='ffill')

    # --- Backtest Simulation ---
    balance = 100000.0
    equity = 100000.0
    positions = []
    equity_curve = []
    log = []

    for i in range(2, len(data)):
        current_price = data['open'].iloc[i]

        # --- Manage Open Positions ---
        for p in list(positions):
            pnl = (current_price - p['entry_price']) * p['size'] if p['type'] == 'long' else (p['entry_price'] - current_price) * p['size']

            if (p['type'] == 'long' and current_price <= p['sl']) or (p['type'] == 'short' and current_price >= p['sl']):
                balance += pnl
                positions.remove(p)
                continue

            if config['trailing_atr_multiplier'] > 0:
                if p['type'] == 'long' and current_price - p['entry_price'] > data['atr'].iloc[i] * config['trailing_atr_multiplier']:
                    p['sl'] = max(p['sl'], current_price - data['atr'].iloc[i] * config['trailing_atr_multiplier'])

            initial_risk = abs(p['entry_price'] - p['sl_initial'])
            for level_idx, level in enumerate(config['partial_close_levels']):
                if not p['partial_close_triggered'][level_idx] and pnl >= initial_risk * (level_idx + 1):
                    close_size = p['initial_size'] * level
                    balance += (current_price - p['entry_price']) * close_size if p['type'] == 'long' else (p['entry_price'] - current_price) * close_size
                    p['size'] -= close_size
                    p['partial_close_triggered'][level_idx] = True

        # --- Entry Logic ---
        can_open_new_trade = len(positions) == 0 or (config['pyramiding_allowed'] and len(positions) < config['max_pyramids'])
        if can_open_new_trade:
            is_uptrend = data['ema_fast_h1'].iloc[i-1] > data['ema_slow_h1'].iloc[i-1] and data['adx'].iloc[i-1] > config['adx_threshold']
            is_pullback_buy = data['rsi'].iloc[i-1] < 40 and data['rsi'].iloc[i-2] >= 40

            if is_uptrend and is_pullback_buy:
                sl = current_price - data['atr'].iloc[i] * config['atr_multiplier_sl']
                tp = current_price + data['atr'].iloc[i] * config['atr_multiplier_tp']

                if config['mode'] == 'monitor':
                    log.append(f"SIGNAL: LONG at {current_price}")
                elif config['mode'] in ['auto', 'shadow']:
                    size = (balance * config['risk_percent'] / 100) / (current_price - sl)
                    if config['mode'] == 'auto':
                        positions.append({
                            'type': 'long', 'entry_price': current_price, 'sl': sl, 'tp': tp,
                            'sl_initial': sl, 'size': size, 'initial_size': size,
                            'partial_close_triggered': [False] * len(config['partial_close_levels'])
                        })
                    log.append(f"PLANNED: LONG at {current_price} with size {size}")

            is_downtrend = data['ema_fast_h1'].iloc[i-1] < data['ema_slow_h1'].iloc[i-1] and data['adx'].iloc[i-1] > config['adx_threshold']
            is_pullback_sell = data['rsi'].iloc[i-1] > 60 and data['rsi'].iloc[i-2] <= 60

            if is_downtrend and is_pullback_sell:
                sl = current_price + data['atr'].iloc[i] * config['atr_multiplier_sl']
                tp = current_price - data['atr'].iloc[i] * config['atr_multiplier_tp']

                if config['mode'] == 'monitor':
                    log.append(f"SIGNAL: SHORT at {current_price}")
                elif config['mode'] in ['auto', 'shadow']:
                    size = (balance * config['risk_percent'] / 100) / (sl - current_price)
                    if config['mode'] == 'auto':
                        positions.append({
                            'type': 'short', 'entry_price': current_price, 'sl': sl, 'tp': tp,
                            'sl_initial': sl, 'size': size, 'initial_size': size,
                            'partial_close_triggered': [False] * len(config['partial_close_levels'])
                        })
                    log.append(f"PLANNED: SHORT at {current_price} with size {size}")


        # --- Update Equity Curve ---
        equity = balance
        for p in positions:
            pnl = (current_price - p['entry_price']) * p['size'] if p['type'] == 'long' else (p['entry_price'] - current_price) * p['size']
            equity += pnl
        equity_curve.append(equity)

    return pd.Series(equity_curve, index=data.index[2:])

if __name__ == '__main__':
    try:
        config = load_config()
        data = pd.read_csv('XAUUSD_M15.csv', index_col='time', parse_dates=True)
    except FileNotFoundError:
        print("config.json or XAUUSD_M15.csv not found. Please ensure they are in the root directory.")
        exit()

    equity_curve = run_backtest(data, config)

    print("Backtest Results")
    print("----------------")
    print(f"Final Portfolio Value: ${equity_curve.iloc[-1]:.2f}")

    plt.figure(figsize=(12, 8))
    plt.plot(equity_curve)
    plt.title('Portfolio Value Over Time')
    plt.xlabel('Date')
    plt.ylabel('Portfolio Value ($)')
    plt.grid(True)
    plt.savefig('backtest_report.png')

    equity_curve.to_csv('backtest_report.csv')
