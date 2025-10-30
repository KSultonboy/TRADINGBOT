#!/bin/bash
# Check if python3 is installed
if ! command -v python3 &> /dev/null
then
    echo "python3 could not be found, please install it."
    exit
fi

# Create a virtual environment
if [ ! -d "venv" ]; then
    python3 -m venv venv
fi

# Install dependencies into the virtual environment
venv/bin/pip install -q --upgrade pip
venv/bin/pip install -q pandas numpy matplotlib

# Run the backtest script
venv/bin/python3 signal_backtest.py
