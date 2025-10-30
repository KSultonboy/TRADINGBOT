//+------------------------------------------------------------------+
//|                                                 AutoTrendEA.mq5 |
//|                        Copyright 2025, Your Name (or Company) |
//|                                             https://example.com |
//+------------------------------------------------------------------+
#property copyright "Copyright 2025, Your Name (or Company)"
#property link      "https://example.com"
#property version   "4.00" // The definitive version
#property strict

#include <Trade/Trade.mqh>
#include <Trade/PositionInfo.mqh>
#include <Trade/AccountInfo.mqh>
#include <Trade/DealInfo.mqh>

// --- Structs ---
struct PositionState {
    long     ticket;
    int      partialCloseBitmask;
    double   initialStopLoss;
};

// --- Inputs ---
input string                SymbolName                = "XAUUSD";
input ENUM_TIMEFRAMES       Timeframe                 = PERIOD_M15;
input string                Mode                      = "auto";
input double                RiskPercent               = 1.0;
input double                MaxDrawdownPercent        = 5.0;
input double                MaxDailyLossPercent       = 2.0;
input int                   MaxConsecutiveLosses      = 3;
input int                   MaxOpenPositions          = 1;
input int                   EmaFastPeriod             = 50;
input int                   EmaSlowPeriod             = 200;
input int                   AdxPeriod                 = 14;
input double                AdxThreshold              = 20.0;
input int                   AtrPeriod                 = 14;
input double                AtrMultiplierSl           = 1.5;
input double                AtrMultiplierTp           = 3.0;
input double                TrailingAtrMultiplier     = 1.0;
input bool                  PyramidingAllowed         = false;
input int                   MaxPyramids               = 2;
input double                PyramidDistanceAtr        = 1.0;
input ulong                 MagicNumber               = 987654;
input int                   Deviation                 = 20;
input string                LoggingPath               = "trades.log";
input string                ErrorsLogPath             = "errors.log";
input string                MetricsPath               = "metrics.csv";
input string                OperationalHoursStartUtc  = "00:00";
input string                OperationalHoursEndUtc    = "23:59";
string                      PartialCloseLevelsStr     = "[0.25,0.5,0.75]";

// --- Globals ---
CTrade              trade;
CAccountInfo        accountInfo;
CPositionInfo       positionInfo;
CDealInfo           dealInfo;
int                 consecutiveLosses = 0;
double              dailyPnl = 0.0;
datetime            lastDailyResetTime = 0;
double              partialCloseLevels[];
PositionState       managedPositions[];

// --- Function Prototypes ---
void LoadConfiguration();
string GetJsonValue(string json, string key);
void OnTick();
void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result);
void CheckForTrendAndEnter();
void ManageOpenPositions();
bool IsRiskBreached();
double CalculateLotSize(double sl);
void WriteDailyMetrics();
void LogError(string message, ulong code);
void LogTrade(string status, string type, double price, double sl, double tp, double lots, double adx, double atr);
bool IsWithinOperationalHours();
PositionState GetPositionState(long ticket);
void SetPositionState(long ticket, PositionState state);
void ArrayRemove(PositionState &arr[], int index, int count);


//+------------------------------------------------------------------+
//| OnInit                                                           |
//+------------------------------------------------------------------+
int OnInit() {
    trade.SetExpertMagicNumber(MagicNumber);
    trade.SetDeviationInPoints(Deviation);
    trade.SetTypeFillingBySymbol(SymbolName);
    LoadConfiguration();
    StringSplit(PartialCloseLevelsStr, ',', partialCloseLevels);
    ArrayResize(managedPositions, 0);
    return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| OnTick                                                           |
//+------------------------------------------------------------------+
void OnTick() {
    static datetime lastBarTime = 0;
    datetime currentBarTime = (datetime)SeriesInfoInteger(SymbolName, Timeframe, SERIES_LASTBAR_DATE);
    if(lastBarTime >= currentBarTime) return;
    lastBarTime = currentBarTime;

    if(TimeDay(lastDailyResetTime) != TimeDay(TimeCurrent())) {
        WriteDailyMetrics();
        dailyPnl = 0.0;
        lastDailyResetTime = TimeCurrent();
    }

    if(!IsWithinOperationalHours()) return;
    if(Mode != "monitor" && IsRiskBreached()) return;

    CheckForTrendAndEnter();
    ManageOpenPositions();
}

//+------------------------------------------------------------------+
//| CheckForTrendAndEnter                                            |
//+------------------------------------------------------------------+
void CheckForTrendAndEnter() {
    if(PositionsTotal() >= MaxOpenPositions) return;

    // --- Indicator calculations ---
    double emaFast[], emaSlow[], adx[], atr[], rsi[];
    CopyBuffer(iMA(SymbolName, Timeframe, EmaFastPeriod, 0, MODE_EMA, PRICE_CLOSE), 0, 0, 3, emaFast);
    CopyBuffer(iMA(SymbolName, Timeframe, EmaSlowPeriod, 0, MODE_EMA, PRICE_CLOSE), 0, 0, 3, emaSlow);
    CopyBuffer(iADX(SymbolName, Timeframe, AdxPeriod), 0, 0, 3, adx);
    CopyBuffer(iATR(SymbolName, Timeframe, AtrPeriod), 0, 0, 3, atr);
    CopyBuffer(iRSI(SymbolName, Timeframe, 14, PRICE_CLOSE), 0, 0, 3, rsi);

    // --- Higher timeframe trend confirmation ---
    double emaFastHTF[], emaSlowHTF[];
    CopyBuffer(iMA(SymbolName, PERIOD_H1, EmaFastPeriod, 0, MODE_EMA, PRICE_CLOSE), 0, 0, 3, emaFastHTF);
    CopyBuffer(iMA(SymbolName, PERIOD_H1, EmaSlowPeriod, 0, MODE_EMA, PRICE_CLOSE), 0, 0, 3, emaSlowHTF);

    bool isUptrend = emaFastHTF[1] > emaSlowHTF[1] && adx[1] > AdxThreshold;
    bool isDowntrend = emaFastHTF[1] < emaSlowHTF[1] && adx[1] > AdxThreshold;

    bool isPullbackBuy = rsi[1] < 40 && rsi[2] >= 40;
    bool isPullbackSell = rsi[1] > 60 && rsi[2] <= 60;

    if(isUptrend && isPullbackBuy) {
        double sl = SymbolInfoDouble(SymbolName, SYMBOL_ASK) - atr[1] * AtrMultiplierSl;
        double tp = SymbolInfoDouble(SymbolName, SYMBOL_ASK) + atr[1] * AtrMultiplierTp;
        double lots = CalculateLotSize(sl);

        if(Mode == "monitor") {
            LogTrade("SIGNAL", "LONG", SymbolInfoDouble(SymbolName, SYMBOL_ASK), sl, tp, lots, adx[1], atr[1]);
            return;
        }

        if(lots > 0) {
            if(Mode == "auto") {
                if(PositionsTotal() == 0) trade.Buy(lots, SymbolName, SymbolInfoDouble(SymbolName, SYMBOL_ASK), sl, tp, "AutoTrendEA Buy");
                else if(PyramidingAllowed && PositionsTotal() < MaxPyramids && positionInfo.SelectByIndex(PositionsTotal() - 1) && positionInfo.Profit() > atr[1] * PyramidDistanceAtr)
                    trade.Buy(lots, SymbolName, SymbolInfoDouble(SymbolName, SYMBOL_ASK), sl, tp, "AutoTrendEA Pyramid Buy");
            } else if(Mode == "shadow") {
                LogTrade("PLANNED", "LONG", SymbolInfoDouble(SymbolName, SYMBOL_ASK), sl, tp, lots, adx[1], atr[1]);
            }
        }
    } else if(isDowntrend && isPullbackSell) {
        double sl = SymbolInfoDouble(SymbolName, SYMBOL_BID) + atr[1] * AtrMultiplierSl;
        double tp = SymbolInfoDouble(SymbolName, SYMBOL_BID) - atr[1] * AtrMultiplierTp;
        double lots = CalculateLotSize(sl);

        if(Mode == "monitor") {
            LogTrade("SIGNAL", "SHORT", SymbolInfoDouble(SymbolName, SYMBOL_BID), sl, tp, lots, adx[1], atr[1]);
            return;
        }

        if(lots > 0) {
            if(Mode == "auto") {
                if(PositionsTotal() == 0) trade.Sell(lots, SymbolName, SymbolInfoDouble(SymbolName, SYMBOL_BID), sl, tp, "AutoTrendEA Sell");
                 else if(PyramidingAllowed && PositionsTotal() < MaxPyramids && positionInfo.SelectByIndex(PositionsTotal() - 1) && positionInfo.Profit() > atr[1] * PyramidDistanceAtr)
                    trade.Sell(lots, SymbolName, SymbolInfoDouble(SymbolName, SYMBOL_BID), sl, tp, "AutoTrendEA Pyramid Sell");
            } else if(Mode == "shadow") {
                LogTrade("PLANNED", "SHORT", SymbolInfoDouble(SymbolName, SYMBOL_BID), sl, tp, lots, adx[1], atr[1]);
            }
        }
    }
}

//+------------------------------------------------------------------+
//| ManageOpenPositions                                              |
//+------------------------------------------------------------------+
void ManageOpenPositions() {
    for(int i = PositionsTotal() - 1; i >= 0; i--) {
        if(!positionInfo.SelectByIndex(i) || positionInfo.Magic() != MagicNumber) continue;

        long ticket = positionInfo.Ticket();
        double atr[];
        CopyBuffer(iATR(SymbolName, Timeframe, AtrPeriod), 0, 0, 2, atr);

        // Trailing Stop
        if(positionInfo.PositionType() == POSITION_TYPE_BUY) {
            double newSl = SymbolInfoDouble(SymbolName, SYMBOL_BID) - atr[1] * TrailingAtrMultiplier;
            if(newSl > positionInfo.StopLoss()) trade.PositionModify(ticket, newSl, positionInfo.TakeProfit());
        } else {
            double newSl = SymbolInfoDouble(SymbolName, SYMBOL_ASK) + atr[1] * TrailingAtrMultiplier;
            if(newSl < positionInfo.StopLoss()) trade.PositionModify(ticket, newSl, positionInfo.TakeProfit());
        }

        // Partial Close
        PositionState state = GetPositionState(ticket);
        if(state.ticket == 0) continue; // Should not happen
        double initialRisk = MathAbs(positionInfo.PriceOpen() - state.initialStopLoss);
        double currentProfit = positionInfo.Profit();

        for(int j=0; j < ArraySize(partialCloseLevels); j++) {
            if((state.partialCloseBitmask & (1 << j)) == 0 && currentProfit > 0 && initialRisk > 0 && currentProfit / initialRisk >= (j+1)) {
                double lot = NormalizeDouble(positionInfo.Volume() * partialCloseLevels[j], 2);
                if (lot > 0) {
                    if(trade.PositionClose(ticket, lot)) {
                        state.partialCloseBitmask |= (1 << j);
                        SetPositionState(ticket, state);
                    }
                }
            }
        }
    }
}

//+------------------------------------------------------------------+
//| OnTradeTransaction                                               |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request, const MqlTradeResult &result) {
    if(request.magic != MagicNumber && trans.magic != MagicNumber) return;

    if(trans.type == TRADE_TRANSACTION_DEAL_ADD && dealInfo.Select(trans.deal)) {
        if(dealInfo.Entry() == DEAL_ENTRY_IN && dealInfo.PositionId() != 0) {
            PositionState newState;
            newState.ticket = dealInfo.PositionId();
            newState.initialStopLoss = request.sl;
            newState.partialCloseBitmask = 0;

            int size = ArraySize(managedPositions);
            ArrayResize(managedPositions, size + 1);
            managedPositions[size] = newState;
        } else if (dealInfo.Entry() == DEAL_ENTRY_OUT) {
             for(int i = 0; i < ArraySize(managedPositions); i++) {
                if(managedPositions[i].ticket == dealInfo.PositionId()) {
                    ArrayRemove(managedPositions, i, 1);
                    break;
                }
            }
        }

        if(dealInfo.Profit() != 0) {
            dailyPnl += dealInfo.Profit();
            consecutiveLosses = (dealInfo.Profit() > 0) ? 0 : consecutiveLosses + 1;
        }
    }
}

// --- Helper and Utility Functions ---
#define GET_JSON_VALUE(T,V,C,K) V = (T)GetJsonValue(C,K)
void LoadConfiguration() {
    string config;
    int handle = FileOpen("config.json", FILE_READ|FILE_TXT);
    if(handle == INVALID_HANDLE) return;
    config = FileReadString(handle);
    FileClose(handle);

    SymbolName = GetJsonValue(config, "symbol");
    Mode = GetJsonValue(config, "mode");
    GET_JSON_VALUE(double, RiskPercent, config, "risk_percent");
    GET_JSON_VALUE(int, EmaFastPeriod, config, "ema_fast");
    GET_JSON_VALUE(int, EmaSlowPeriod, config, "ema_slow");
    PartialCloseLevelsStr = GetJsonValue(config, "partial_close_levels");
    StringReplace(PartialCloseLevelsStr, "[", "");
    StringReplace(PartialCloseLevelsStr, "]", "");
}

string GetJsonValue(string json, string key) {
    string search = "\"" + key + "\":";
    int start = StringFind(json, search);
    if (start < 0) return "";
    start += StringLen(search);

    // Trim leading whitespace and colons
    while(StringGetCharacter(json, start) == ' ' || StringGetCharacter(json, start) == '\t' || StringGetCharacter(json, start) == ':') {
        start++;
    }

    char firstChar = StringGetCharacter(json, start);
    int end = -1;

    if (firstChar == '\"') { // String value
        start++;
        end = StringFind(json, "\"", start);
    } else if (firstChar == '[') { // Array value
        end = StringFind(json, "]", start);
        if(end != -1) end++;
    } else { // Numeric or boolean value
        end = StringFind(json, ",", start);
        if (end < 0) {
            end = StringFind(json, "}", start);
        }
    }

    if (end < 0) return "";

    string result = StringSubstr(json, start, end - start);
    StringTrimLeft(result);
    StringTrimRight(result);
    return result;
}

bool IsRiskBreached() {
    accountInfo.Refresh();
    if(accountInfo.Equity() / accountInfo.Balance() - 1 < -MaxDrawdownPercent / 100) return true;
    if(dailyPnl < -accountInfo.Balance() * MaxDailyLossPercent / 100) return true;
    if(consecutiveLosses >= MaxConsecutiveLosses) return true;
    return false;
}

double CalculateLotSize(double sl) {
    accountInfo.Refresh();
    double riskAmount = accountInfo.Equity() * RiskPercent / 100;
    double price = SymbolInfoDouble(SymbolName, SYMBOL_ASK);
    if (sl > price) price = SymbolInfoDouble(SymbolName, SYMBOL_BID);
    double slDist = MathAbs(price - sl);
    double tickValue = SymbolInfoDouble(SymbolName, SYMBOL_TRADE_TICK_VALUE);
    if(slDist == 0 || tickValue == 0) return 0.0;
    double lotSize = riskAmount / (slDist * tickValue / SymbolInfoDouble(SymbolName, SYMBOL_TRADE_TICK_SIZE));
    double minLot = SymbolInfoDouble(SymbolName, SYMBOL_VOLUME_MIN);
    double maxLot = SymbolInfoDouble(SymbolName, SYMBOL_VOLUME_MAX);
    double lotStep = SymbolInfoDouble(SymbolName, SYMBOL_VOLUME_STEP);
    lotSize = MathFloor(lotSize / lotStep) * lotStep;
    if (lotSize < minLot) lotSize = minLot;
    if (lotSize > maxLot) lotSize = maxLot;
    return lotSize;
}

void WriteDailyMetrics() {
    int handle = FileOpen(MetricsPath, FILE_WRITE|FILE_READ|FILE_CSV);
    if(handle != INVALID_HANDLE) {
        if(FileSize(handle) == 0) FileWriteString(handle, "time,equity,pnl,drawdown\n");
        FileSeek(handle, 0, SEEK_END);
        accountInfo.Refresh();
        string line = TimeToString(TimeCurrent(), TIME_DATE) + "," + DoubleToString(accountInfo.Equity(), 2) + "," + DoubleToString(dailyPnl, 2) + "," + DoubleToString(accountInfo.Equity() / accountInfo.Balance() - 1, 4);
        FileWriteString(handle, line + "\n");
        FileClose(handle);
    }
}

PositionState GetPositionState(long ticket) {
    for(int i = 0; i < ArraySize(managedPositions); i++) if(managedPositions[i].ticket == ticket) return managedPositions[i];
    PositionState emptyState; emptyState.ticket = 0; return emptyState;
}

void SetPositionState(long ticket, PositionState state) {
    for(int i = 0; i < ArraySize(managedPositions); i++) if(managedPositions[i].ticket == ticket) { managedPositions[i] = state; return; }
}

void LogError(string message, ulong code) {
    int handle = FileOpen(ErrorsLogPath, FILE_WRITE|FILE_READ|FILE_TXT);
    if(handle != INVALID_HANDLE) {
        FileSeek(handle, 0, SEEK_END);
        FileWriteString(handle, TimeToString(TimeCurrent(), TIME_DATE|TIME_SECONDS) + " | " + message + " | Error code: " + (string)code + "\n");
        FileClose(handle);
    }
}

void LogTrade(string status, string type, double price, double sl, double tp, double lots, double adx, double atr) {
    int handle = FileOpen(LoggingPath, FILE_WRITE|FILE_READ|FILE_TXT);
    if(handle != INVALID_HANDLE) {
        FileSeek(handle, 0, SEEK_END);
        string json = "{\"timestamp\":\"" + TimeToString(TimeCurrent(), TIME_DATE|TIME_SECONDS) + "\",\"symbol\":\"" + SymbolName + "\",\"mode\":\"" + Mode + "\",\"status\":\"" + status + "\",\"type\":\"" + type + "\",\"price\":" + DoubleToString(price, _Digits) + ",\"sl\":" + DoubleToString(sl, _Digits) + ",\"tp\":" + DoubleToString(tp, _Digits) + ",\"lots\":" + DoubleToString(lots, 2) + "}";
        FileWriteString(handle, json + "\n");
        FileClose(handle);
    }
}

bool IsWithinOperationalHours() {
    datetime currentTime = TimeUTC();
    int startHour = (int)StringSubstr(OperationalHoursStartUtc, 0, 2);
    int startMin = (int)StringSubstr(OperationalHoursStartUtc, 3, 2);
    int endHour = (int)StringSubstr(OperationalHoursEndUtc, 0, 2);
    int endMin = (int)StringSubstr(OperationalHoursEndUtc, 3, 2);
    MqlDateTime dt; TimeToStruct(currentTime, dt);
    int now = dt.hour * 60 + dt.min;
    int start = startHour * 60 + startMin;
    int end = endHour * 60 + endMin;
    if (start <= end) return now >= start && now <= end;
    else return now >= start || now <= end;
}

void ArrayRemove(PositionState &arr[], int index, int count)
{
    if(count <= 0 || index < 0 || index >= ArraySize(arr)) return;
    int size = ArraySize(arr);
    int newSize = size - count;
    for(int i = index; i < newSize; i++) arr[i] = arr[i+count];
    ArrayResize(arr, newSize);
}
