import UIKit

// 组件用例台（组件 Tab 的 UIKit 实现）：
// 二级分段（基础/扩展/组件关系）→ 分组列表（按 group）→ 详情页。

/// 组件 Tab 导航外壳：顶部分段切换二级，下方 insetGrouped 列表按分组展示 case。
final class ComponentTestbenchViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {

  private let segmentedControl = UISegmentedControl(items: DemoSegment.allCases.map(\.title))
  private let tableView = UITableView(frame: .zero, style: .insetGrouped)

  /// 当前分段下的分组数据，保持首次出现顺序。
  private var groups: [(name: String, cases: [DemoCase])] = []

  override func viewDidLoad() {
    super.viewDidLoad()
    title = "组件用例"
    view.backgroundColor = .systemBackground
    setupUI()
    segmentedControl.selectedSegmentIndex = 0
    reloadForSelectedSegment()
  }

  private func setupUI() {
    segmentedControl.addTarget(self, action: #selector(segmentChanged), for: .valueChanged)
    segmentedControl.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(segmentedControl)

    tableView.dataSource = self
    tableView.delegate = self
    tableView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(tableView)

    NSLayoutConstraint.activate([
      segmentedControl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
      segmentedControl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      segmentedControl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

      tableView.topAnchor.constraint(equalTo: segmentedControl.bottomAnchor, constant: 10),
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
  }

  @objc private func segmentChanged() {
    reloadForSelectedSegment()
  }

  private func reloadForSelectedSegment() {
    let segment = DemoSegment.allCases[segmentedControl.selectedSegmentIndex]
    let cases = DemoCaseCatalog.componentCases.filter { $0.segment == segment }
    var order: [String] = []
    var bucket: [String: [DemoCase]] = [:]
    for c in cases {
      if bucket[c.group] == nil { order.append(c.group) }
      bucket[c.group, default: []].append(c)
    }
    groups = order.map { (name: $0, cases: bucket[$0] ?? []) }
    tableView.reloadData()
  }

  // MARK: - UITableView

  func numberOfSections(in tableView: UITableView) -> Int { groups.count }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    groups[section].cases.count
  }

  func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    groups[section].name
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let reuseID = "caseCell"
    let cell = tableView.dequeueReusableCell(withIdentifier: reuseID)
      ?? UITableViewCell(style: .subtitle, reuseIdentifier: reuseID)
    let demoCase = groups[indexPath.section].cases[indexPath.row]
    cell.textLabel?.text = demoCase.title
    cell.detailTextLabel?.text = demoCase.assertion
    cell.detailTextLabel?.textColor = .secondaryLabel
    cell.detailTextLabel?.numberOfLines = 0
    cell.accessoryType = .disclosureIndicator
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    let demoCase = groups[indexPath.section].cases[indexPath.row]
    navigationController?.pushViewController(DemoCaseDetailViewController(demoCase: demoCase), animated: true)
  }
}
