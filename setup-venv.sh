#!/bin/bash
# Setup Python virtual environment for WAF load testing

set -e

echo "=========================================="
echo "Setting up Python Virtual Environment"
echo "=========================================="
echo ""

# Check if Python 3 is available
if ! command -v python3 &> /dev/null; then
    echo "Error: Python 3 is required but not installed"
    exit 1
fi

PYTHON_VERSION=$(python3 --version)
echo "Found: $PYTHON_VERSION"
echo ""

# Create virtual environment
if [ ! -d "venv" ]; then
    echo "Creating virtual environment..."
    python3 -m venv venv
    echo "✓ Virtual environment created"
else
    echo "✓ Virtual environment already exists"
fi

# Activate virtual environment
echo ""
echo "Activating virtual environment..."
source venv/bin/activate

# Upgrade pip
echo ""
echo "Upgrading pip..."
pip install --upgrade pip --quiet

# Install requirements
echo ""
echo "Installing requirements..."
pip install -r requirements.txt

echo ""
echo "=========================================="
echo "Setup Complete!"
echo "=========================================="
echo ""
echo "To activate the virtual environment in the future, run:"
echo "  source venv/bin/activate"
echo ""
echo "To run WAF tests:"
echo "  source venv/bin/activate"
echo "  ./waf-load-tester.py https://gaig-pdf-alb-1137217592.us-east-1.elb.amazonaws.com/ -n 100 -c 10"
echo ""
echo "Or use the helper script (automatically uses venv):"
echo "  ./run-waf-tests.sh"
echo ""
