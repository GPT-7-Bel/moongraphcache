# MoonGraphCache

MoonGraphCache 是一个用 MoonBit 编写的 GraphQL 客户端缓存库。任务列表和详情页各自查询同一条任务时，两份响应按对象类型和 ID 汇合。改标题只需写入一次，两个视图就能同时收到更新。服务器拒绝一次编辑时，缓存可以撤销这次编辑并保留其他请求的结果。

## 运行任务看板示例

需要 MoonBit、Node.js 22 或以上版本和 npm。在仓库根目录运行以下命令。

```sh
moon build --release --target js examples/board
npm ci --prefix interop --ignore-scripts
npm test --prefix interop
```

示例会在本机随机端口启动 GraphQL 服务。任务由 `Draft` 改为带前后空格的 `Reviewed` 时，两个视图会先显示输入值，再显示服务器修正后的标题。随后提交空白标题，服务端拒绝，两个视图一起恢复为 `Reviewed`。最后在一次编辑尚未确认时保存并重新打开看板，恢复的是已确认标题。每一步都会对照 Apollo Client 的结果，并检查详情中的备注仍然存在。

[看板应用](examples/board/board.mbt) 用 MoonBit 处理订阅、提交、回滚和恢复。[互操作测试](interop/board.cjs) 用 Node 提供 HTTP 传输、graphql-js 服务和独立的 Apollo 缓存。

如果备注服务暂时故障，GraphQL 会同时返回任务数据、值为 `null` 的备注以及错误路径。看板保留能读取的任务字段，重新查询后恢复备注。编辑请求收到错误时则撤销该次乐观修改。

## 工单详情乱序返回

运行 `moon run examples/workorders`。示例固定了操作顺序，使乱序响应可以在本地稳定复现。工单进入 `assigned` 后，早先发出的详情请求携带旧状态 `open` 返回。页面保留 `assigned`，并从这次响应补上备注。随后一次关闭操作遭拒，页面从 `closed` 回到 `assigned`。程序会校验每一步的字段值。

## 巡检应用离线重开

在仓库根目录运行以下两条命令。示例只用 Node.js 的内置模块读写磁盘。

```sh
moon build --release --target js examples/inspection
node examples/inspection/session.cjs
```

第一个进程在审核仍待确认时将快照写入临时文件并退出。第二个进程从文件恢复 B-12 站点，校验读数为 24，状态为已确认的 `recorded`。要手动分开两次运行，可给脚本传入 `save shift.json`，再传入 `open shift.json`。

## 库用法

在应用的模块根目录安装发布版本。

```sh
moon add GPT-7-Bel/moongraphcache@0.2.0
```

在调用方的 `moon.pkg` 中导入缓存库。

```moonbit
import { "GPT-7-Bel/moongraphcache" @cache }
```

```moonbit
let cache = @cache.Cache::new()
let list = @cache.prepare("{ tasks { __typename id title } }")
cache.write(list, {
  "tasks": [{ "__typename": "Task", "id": "7", "title": "Draft" }],
})
let stop = cache.watch(list, view => println(view.data.stringify()))
let mutation = @cache.prepare("mutation { rename { __typename id title } }")
let request = cache.begin(mutation)
request.optimistic({
  "rename": { "__typename": "Task", "id": "7", "title": "Reviewed" },
})
request.reject()
stop()
```

- 在发出网络请求时调用 `begin`。服务器返回后，将 GraphQL 响应的 `data` 对象交给 `resolve`。每个字段按本机请求发起顺序处理，先发起的响应迟到时仍可补全其他请求尚未写过的字段。
- `read` 返回数据和缺失字段的路径，例如 `/tasks/0/note`。服务器明确返回的 `null` 属于已有数据。业务层决定如何处理含 `errors` 的部分响应。
- 从 0.2.0 起，编辑表单可以用 `read_confirmed` 读取服务器已确认的字段，与 `read` 返回的当前编辑值并排显示。
- `watch` 立即交付当前结果，随后在所读数据变化时通知。调用返回的函数可取消订阅。
- `snapshot` 将已确认的值写成字符串，`Cache::restore` 可在新会话中恢复。宿主负责保存字符串、按用户隔离存储和联网后的刷新。

## 当前支持范围

支持查询和变更、嵌套列表、字段别名、带参数字段、操作名、变量和默认值，以及字段上的 `@skip` 与 `@include`。使用符合服务端 schema 的文档。选取 `__typename` 和标识字段即可让对象跨查询共享。默认标识字段是 `id`，也可按类型指定。匿名或缺少标识的对象嵌在父字段中，写入时整体替换。

0.2.0 支持命名片段、内联片段和展开位置的 `@skip`、`@include`。subscription 操作、分页合并与离线写入重试仍属后续范围。

## 共用字段与按类型查询

看板把列表和详情所需的公共字段定义为 `fragment TaskCard on Task { id title }`。这两个查询都选取 `__typename ...TaskCard`，详情另选 `note`。读写多态结果时，在有类型条件的对象上显式选择 `__typename`，可使用别名；缓存据此判断哪些字段属于当前类型。

如果文档含有接口、联合类型或自定义根类型，把 `FragmentSchema::introspection_query()` 发送给服务端，将响应的 `data` 对象传给 `FragmentSchema::from_introspection`，再通过 `prepare(document, schema~)` 绑定查询。不能使用内省的应用也可用 `FragmentSchema::new` 配置根类型名以及抽象类型对应的具体类型。

搜索页加载多个类型后，可直接按实体键读取详情卡片，省去重放列表查询。对象不存在或类型不匹配时返回 `None`；对象存在但字段缺失时，结果的 `missing` 给出相对路径。

```moonbit
let card = @cache.prepare_fragment("fragment PersonCard on Person { id name }", "PersonCard")
let person = cache.read_fragment(card, type_name="Person", id="7")
```

运行以下示例可以从 graphql-js 获取真实的 schema 内省和查询结果。搜索结果包含 ID 同为 7 的任务和人员。改名只更新人员标签，恢复快照后仍能区分两者；结果会与 Apollo Client 比对。

```sh
moon build --release --target js examples/search
npm ci --prefix interop --ignore-scripts
node interop/search.cjs
```

## 验证

```sh
moon check --target all
moon build --target all
moon test --target all
moon doc
```

核心测试覆盖乱序响应、并发编辑的确认和回滚、重复关闭请求、缺失值、回调中再次写入、损坏快照和写入中途出错时的原子性。依赖、测试工具和样本的来源见 [SOURCES.md](SOURCES.md)。

工单并发测试让三个请求分别修改状态、状态与负责人、负责人，遍历 6 种返回顺序和 8 种确认或拒绝组合。每次响应后分别比较界面可见值和服务器已确认值。

[GitHub Actions](https://github.com/GPT-7-Bel/moongraphcache/actions/workflows/ci.yml) 在 Linux 上固定使用 MoonBit `1.0.0-rc1+3c0520448` 和 Node.js 22，同时运行以上命令和四个应用示例。要独立验证本版 Mooncakes 包，在项目根目录运行 `python tools/verify_registry.py`。脚本新建临时消费者，安装确切版本，核对依赖来源，再验证片段读取、编辑回滚和离线恢复。需要 Python 3、MoonBit 和 Node.js。
