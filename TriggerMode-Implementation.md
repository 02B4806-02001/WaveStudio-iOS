# Trigger 模式实现总结

## 架构概览

触发系统在 `AudioEngineManager` 中实现，核心入口是 `snapshotWindowForDisplay` → `alignTriggeredWindow`，由 `publishWaveforms` 定时器驱动（30 FPS）。

---

## 数据结构

```swift
struct TriggerLockState {
    var lastTriggerSampleIndex: Int?            // 上一次触发在全局样本中的索引
    var smoothedPreviousSample: Float = 0
    var estimatedPeriodSamples: Double?         // 估计的周期（样本数）
    var lastTriggerFingerprint: [Float] = []    // 历史指纹（24个样本）
    var phaseErrorRatioEMA: Double = 0          // 相位误差指数移动平均
    var conditionedToRenderOffsetEMA: Double = 0 // 条件滤波与原始信号之间的偏移EMA
}
```

两套独立状态（`rawTriggerState` / `filteredTriggerState`），分别用于原始波形和滤波后波形的触发。

---

## 用户可调参数

| 参数 | 默认值 | 说明 |
|------|--------|------|
| `triggerEnabled` | false | 开关 |
| `triggerThreshold` | 0.02 | 触发电平 |
| `triggerDirection` | .rising / .falling | 上升沿 / 下降沿 |
| `triggerHoldoffMs` | 1.0 ms | 触发后忽略时间 |
| `triggerSourceMode` | output / conditioned | 触发源：输出波形 vs 条件滤波波形 |

---

## 核心流程

### 1. 条件滤波信号链（Conditioning）

当 `triggerSourceMode == .conditioned` 时，原始样本经过两级滤波再做触发检测：

- **High-Shelf**：156 Hz、-40 dB、Q=2.0，大幅衰减低频成分
- **Low-Pass**：800 Hz、4 阶 `IntegerRCCascadeFilter`，去除高频噪声

目标是在噪声环境中仍能可靠检测到过零点 / 边缘。

### 2. 过零检测

使用施密特触发器风格的双阈值迟滞：

```
lowThreshold  = threshold - hysteresis
highThreshold = threshold + hysteresis
hysteresis    = max(0.002, threshold × 0.18, RMS × 0.06)
```

**上升沿**：样本低于低阈值则 `armed`，之后检测到从低到高穿越高阈值即记为一次 crossing。下降沿反之。

如果迟滞太严格未检出任何 crossing，回退到简单单阈值扫描。

### 3. 周期估计

两个估算器交替运行（`triggerPeriodEstimatorPhase`）以分散 CPU 开销：

**原始估算器**：对被搜索窗口的信号去均值后做自相关（normalized cross-correlation），在 `minLag ~ maxLag` 范围内找最佳 lag。对较长周期有轻微偏好（bias），帮助 VVVF 信号避免谐波干扰。

**低通辅助估算器**：先通过自适应截止频率的低通（360 Hz、3 阶 `IntegerRCCascadeFilter`）再自相关。低频信号（< 60 Hz）截止频率会降低到 180 Hz 以下。

用 `chooseFundamentalPeriodCandidate` 合并两个估算结果，倾向于低通结果除非原始明显更优。

稳定化：通过 `stabilizedTriggerPeriod` 应用 `maxAcceptedJumpRatio=0.18` 限制，防止周期突变。测量值与前值做 EMA 平滑（α=0.12）。

### 4. 候选 Crossing 评分

所有符合条件的 crossings 经过多维评分函数竞争：

| 评分分量 | 权重 | 说明 |
|---------|------|------|
| **预测分** | 0.82 | 基于历史周期预测的下一次触发位置，高斯核距离评分 |
| **斜率分** | 0.12 | 归一化斜率强度 |
| **半波对称分** | 0.12 | 半个周期前后的波形对称性（dot product） |
| **历史指纹分** | 0.12 | 与上一次触发后波形的 24 样本指纹的余弦相似度 |
| **边缘一致性分** | 0.10 | crossing 前后局部均值差的方向一致性 |
| **参考边缘一致性分** | 0.24 | 对输出信号（原始）的边缘一致性 |
| **锚点分** | 0.10 | crossing 位置与首选锚点（窗口的 1/5 处）的距离 |
| **相位连续性分** | 0.08 | 基于相位误差 EMA 的高斯评分 |

另外施加**半周期混叠惩罚**（-0.22），当候选间距接近半个周期时给予扣分，防止在 PWM / 对称波形上误触发。

### 5. 相位锁定与粘滞（Stickiness）

若得分最高的 crossing 与预测位置差距小但置信度不足（`< 0.52` 或与第二名差距 `< 0.075`），且预测位置的候选没有明显更差，系统会**粘滞在预测位置**，保持显示稳定不抖动。

### 6. 边缘精修（Edge Refinement）

当 `triggerSourceMode == .conditioned` 时，条件滤波信号上的 crossing 与原始输出信号的最佳触发位置之间可能存在偏移。系统通过 `refineRenderCrossingFromConditionedTrigger` 追踪 offset EMA：

- 在原始信号上，以预测位置为中心在 `maxOffset` 半径内搜索
- 加权评分：距离预测位置（1.0）+ 距离条件 crossing（0.3）+ 斜率强度（0.15）
- 若相位误差 EMA > 0.30（不稳定状态），offset EMA 会指数衰减
- deadband 机制：偏差 ≤ 0.75 样本时锁定到预测整数位置，防止抖动

### 7. 窗口提取

选中最佳 crossing 后，从 `crossingIndex - preferredAnchor` 位置截取 `needed` 个样本。`preferredAnchor = 窗口长度的 1/5`，使触发点位于窗口左起约 20% 处，波形主体居中展示。

---

## 保护机制

| 机制 | 说明 |
|------|------|
| **Hysteresis** | 双阈值防抖 |
| **Holdoff** | 触发后 N 样本内忽略新 crossing |
| **Weak signal floor** | RMS < `max(threshold × 0.8, 0.006)` 时跳过触发检测 |
| **Half-cycle alias penalty** | 避免在对称波形上每半周期触发一次 |
| **Period jump clamping** | 周期跳变超过 ±18% 会被拒绝 |
| **Phase error EMA** | 跟踪锁相质量，不稳定时抑制精修 |
| **Crossing 数量裁剪** | 超过 192 个时按步长压缩 |

---

## 关键常量一览

| 常量 | 值 | 用途 |
|------|----|------|
| `triggerMinFundamentalHz` | 1.0 | 最小周期频率 |
| `triggerMaxFundamentalHz` | 240.0 | 最大周期频率 |
| `triggerWeakSignalRMSFloor` | 0.006 | 弱信号判定门限 |
| `triggerConditioningHighShelfHz` | 156.0 | 条件滤波高架频率 |
| `triggerConditioningHighShelfGainDb` | -40.0 | 条件滤波高架增益 |
| `triggerConditioningLowPassHz` | 800.0 | 条件滤波低通频率 |
| `triggerAssistLowPassCutoffHz` | 360.0 | 周期估计辅助低通频率 |
| `triggerCrossingHysteresisRatio` | 0.18 | 迟滞比例 |
| `triggerCrossingHysteresisFloor` | 0.002 | 迟滞下限 |
| `triggerHalfCycleAliasPenalty` | 0.22 | 半周期混叠惩罚 |
| `triggerPredictionWeight` | 0.82 | 预测分权重 |
| `triggerMinimumConfidenceForAcceptance` | 0.52 | 接受最低置信度 |
| `triggerPhaseStickinessMargin` | 0.12 | 相位粘滞容忍度 |
| `triggerRenderRefineMaxOffsetSamples` | 18 | 精修最大偏移 |
| `triggerSearchMaxSamples` | 6144 | 触发搜索窗口最大样本数 |
| `triggerPeriodEstimateMaxSamples` | 2048 | 周期估计最大样本数 |
