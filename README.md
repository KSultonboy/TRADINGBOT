# MT5 Auto Trend Agent

This is a fully automated trend-detection and position-management agent for MetaTrader 5.

## Features

- Trend-first strategy using EMA and ADX indicators.
- Multi-timeframe validation.
- ATR-based Stop Loss and Take Profit.
- Trailing stops.
- Partial close at predefined levels.
- Risk controls (max drawdown, daily loss, consecutive losses).
- Shadow, auto, and monitor modes.

## Installation

1.  **Copy the Expert Advisor file:**
    - Copy `AutoTrendEA.mq5` to the `MQL5/Experts/` directory of your MetaTrader 5 installation.
2.  **Compile the Expert Advisor:**
    - Open the MetaEditor in MetaTrader 5, open `AutoTrendEA.mq5`, and click "Compile".
3.  **Copy the configuration file:**
    - Copy `config.json` to the `MQL5/Files/` directory.
4.  **Attach the EA to a chart:**
    - In the Navigator window, find "AutoTrendEA" under "Expert Advisors".
    - Drag and drop it onto the chart of the desired symbol and timeframe.
    - In the "Inputs" tab, you can adjust the parameters.

## Usage

- **Auto Mode:** The EA will execute trades automatically based on the defined strategy and risk parameters.
- **Shadow Mode:** The EA will not send orders but will log planned trades to `trades.log`.
- **Monitor Mode:** The EA will not send orders but will write signals and metrics to the log.

## Backtesting

The `signal_backtest.py` script can be used to run a historical backtest of the strategy.

### Requirements

- Python 3.9+
- pandas
- numpy
- matplotlib

### Running the backtest

```bash
sh run_local.sh
```

This will run the backtest and generate a `backtest_report.csv` file.
