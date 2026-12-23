[![English](docs/english.svg)](README.md) [![简体中文](docs/chinese.svg)](README.zh-CN.md)

# Y311 冰刺搜索器

在 **Minecraft Java 版 26.4** 的普通主世界中寻找生成在雪村制革厂屋顶上的超高冰刺。CUDA 搜索器筛选候选列，配套的 Java 验证器可以用官方服务端库检查村庄布局、生成完整区块。

## 已确认的种子

| 种子 | X | 最高浮冰方块 Y | Z | 上方方块 |
|---|---:|---:|---:|---|
| `3143662758199079` | 14144250 | 310 | −15338345 | 雪层 |

**Y311 指 Y310 浮冰方块的上表面**，不计上方雪层。该列已在同版本新建的普通主世界中生成到 `FULL` 状态并确认。[原版验证结果](examples/y311.csv) 还包含村庄起始区块、房屋模板和屋顶高度。

在对应版本用该种子创建世界并允许命令，依次输入以下两行，即可从冰刺南侧上方观察。

```text
/gamemode spectator
/tp @s 14144250.5 315 -15338333.5 180 20
```

### 不用 GPU 复核结果

准备 Python 3.10 及以上版本、完整 JDK 25 和官方 Java 版 26.4 服务端包 `server.jar`。通过 `JAVA_HOME` 或 `PATH` 提供 `java` 和 `javac`。下文所有命令都在项目根目录执行。

```sh
python3 verify/verify.py examples/y311.csv --bundle server.jar --column
```

验证器从示例中只读取种子、X、Z，重新生成目标列。预期结果为 `top_y=310`、`display_y=311`、`hit=1`。默认门槛是最高浮冰**方块坐标** Y≥310。可分别使用 `--player` 和 `--move` 对照不同区块加载方式。

## 编译和搜索

搜索器需要 Linux、GNU Make、支持 OpenMP 的 GCC/G++、支持 C++17 的 CUDA 工具链及兼容的 NVIDIA GPU。编译时会生成相位表。单独搜索无需游戏文件。

```sh
make
./build/tannery --help
./build/tannery 3143662758199079 1 > candidates.txt
```

默认用 `-arch=native` 为当前可见的 GPU 编译。交叉编译时，将 Make 变量 `ARCH` 设为编译器支持的目标架构，后续构建沿用相同设置。

两个位置参数 `START COUNT` 表示有符号 64 位种子区间 `[START, START + COUNT)`。也可以用 `--seeds FILE` 读取文件每行的第一列。默认目标高度为 311。可用 `--threads` 控制 CPU 并行度，遇到队列溢出时调小 `--batch`。诊断信息写入标准错误。

候选行按以下顺序输出。

```text
seed x z roof H top ax az lift rot B248 S248 attempt
```

`roof` 和 `top` 分别是预测的屋顶雪块和最高浮冰方块高度，`H` 是冰刺高度，`ax az` 是可能的道路测高点，`lift` 为屋顶相对地面的高度差，`rot=-1` 表示朝向待定。`B248 S248` 为地形估计值，最后一列为生成尝试序号。要跳过布局预筛，直接生成所有候选列，可执行以下命令。

```sh
python3 verify/verify.py candidates.txt --bundle server.jar --hits-only
```

### 首个原版确认命中后停止

```sh
python3 search.py 3143662758199079 1 --bundle server.jar --out runs/example
```

每次指定新的输出目录。默认使用第一张可见 GPU。多卡时用 `--devices` 传入逗号分隔的 CUDA 设备标识，程序会分别设置各进程的可见设备。种子**总数**按连续区间分摊。各卡共用一个 Java 布局验证进程，屋顶对齐后再为对应种子新建世界复核。按确认顺序取首个命中，多卡时不保证种子最小。

- `hits.csv` 的列为 `seed,x,packed_ice_y,z`，最多有一行结果。
- `done` 中的 `confirmed` 表示已确认，`exhausted` 表示已扫完指定区间。缺少该文件时不能认定任务完成。
- `scan-*.log` 和 `verify.log` 保存诊断信息。指定 `--markers N` 后，各进程每扫 N 个种子报告一次进度。

## 搜索原理

道路地面在 Y253 时，雪村制革厂 `snowy_tannery_1` 正顶的雪块可以到 Y259。高度为 52 的冰刺从这里生成，最高浮冰方块可达 Y310。考虑四种房屋朝向，道路测高点与冰刺列在 X、Z 两轴上各相差 3 格。示例中的测高点为 `(14144247, -15338342)`。

搜索器按噪声相位评分，在村庄起点附近寻找高地，筛选气候和冰刺生成尝试。布局验证器先检查实际房屋模板及屋顶列，再生成完整区块。评分阈值、有限的找峰窗口、后续尝试对前序随机抽取的近似都会造成漏检。扫完某一区间不能证明该区间里没有其他高冰刺。直接复核的命中条件只看浮冰高度，判断是否与制革厂重合还要检查结构和模板字段。

## 开发

- `make test` 检查 CPU 参考实现并运行 Python 单元测试。
- `make test-gpu` 另外检查 CUDA 分批、输入校验和已知 Y311 种子。
- `src/` 存放搜索器，`tools/` 生成相位表，`verify/` 包含 Java 和 Python 验证代码。

[MIT 许可证](LICENSE) · [第三方声明](NOTICE.md) · [cubiomes 许可证](third_party/cubiomes/LICENSE)
