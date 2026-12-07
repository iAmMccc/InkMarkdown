//
//  ViewController.swift
//  ExampleApp
//
//  Created by InkMarkdown on 2026/8/18.
//

import UIKit
import InkMarkdown

/// 第一层入口列表：UI 框架选择 + 组件用例台。
class StoreViewController: DemoListViewController {

  private let categories = MainCategory.allCases

  /// 分区：0 = UI 框架选择，1 = 用例台。
  private enum Section: Int, CaseIterable {
    case framework
    case testbench
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = "InkMarkdown Demo"
  }

  override func numberOfSections(in tableView: UITableView) -> Int {
    Section.allCases.count
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    switch Section(rawValue: section) {
    case .framework: return categories.count
    case .testbench: return 1
    case .none: return 0
    }
  }

  override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    switch Section(rawValue: section) {
    case .framework: return "UI 框架"
    case .testbench: return "测试台"
    case .none: return nil
    }
  }

  override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
    switch Section(rawValue: section) {
    case .framework: return "选择渲染框架进入对应的功能演示集。"
    case .testbench: return "按组件逐条验证渲染行为。"
    case .none: return nil
    }
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    switch Section(rawValue: indexPath.section) {
    case .framework:
      let category = categories[indexPath.row]
      return dequeueSubtitleCell(title: category.title, subtitle: category.subtitle)
    case .testbench:
      return dequeueSubtitleCell(title: "组件用例台", subtitle: "逐个组件的渲染用例与判据")
    case .none:
      return UITableViewCell()
    }
  }

  override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    super.tableView(tableView, didSelectRowAt: indexPath)
    switch Section(rawValue: indexPath.section) {
    case .framework:
      let category = categories[indexPath.row]
      navigationController?.pushViewController(CategoryListViewController(mainCategory: category), animated: true)
    case .testbench:
      navigationController?.pushViewController(ComponentTestbenchViewController(), animated: true)
    case .none:
      break
    }
  }
}
