import Cocoa

// MARK: - Undo / Redo

/// 撤销 / 重做。
///
/// 拆到独立文件的原因：它是**唯一**同时改动对象表、z 序与附着关系的逻辑，
/// 而且两个方向（undo / redo）互为镜像 —— 放在一起 review 更容易看出对应关系，
/// 也避免以后改一边忘另一边。
///
/// `.add` / `.delete` 都带 `zOrderBefore` 与 `zOrderAfter`：
/// undo 总是回到 before，redo 总是去到 after。**不再**靠「对象是否还在表里」
/// 反推操作方向 —— 那种写法在加新对象类型或嵌套撤销时会静默出错。
extension AnnotationView {

    func performUndo() {
        guard let action = undoStack.popLast() else { return }
        selectedKey = nil

        switch action {
        case .add(let added, let zOrderBefore, let zOrderAfter):
            for (key, _) in added {
                objects.removeValue(forKey: key)
            }
            zOrder = zOrderBefore
            redoStack.append(.add(objects: added,
                                  zOrderBefore: zOrderBefore,
                                  zOrderAfter: zOrderAfter))

        case .delete(let deleted, let zOrderBefore, let zOrderAfter):
            for (key, obj) in deleted {
                objects[key] = obj
            }
            zOrder = zOrderBefore
            redoStack.append(.delete(objects: deleted,
                                     zOrderBefore: zOrderBefore,
                                     zOrderAfter: zOrderAfter))

        case .move(let colorKey, let delta, let detached):
            if let obj = objects[colorKey] {
                let reverseDelta = CGVector(dx: -delta.dx, dy: -delta.dy)
                obj.move(by: reverseDelta)
                // 撤销移动时把当初被解除的附着关系一并还原
                restoreDetachedAttachments(detached)
                updateAttachedArrows(forParent: colorKey)
                redoStack.append(.move(colorKey: colorKey, delta: delta, detached: detached))
            }

        case .rotate(let colorKey, let angle, let detached):
            if let obj = objects[colorKey] {
                obj.rotate(by: -angle)
                restoreDetachedAttachments(detached)
                updateAttachedArrows(forParent: colorKey)
                redoStack.append(.rotate(colorKey: colorKey, angle: angle, detached: detached))
            }

        case .scale(let colorKey, let factor, let detached):
            if let obj = objects[colorKey] {
                obj.scale(by: 1.0 / factor)
                restoreDetachedAttachments(detached)
                updateAttachedArrows(forParent: colorKey)
                redoStack.append(.scale(colorKey: colorKey, factor: factor, detached: detached))
            }

        case .resize(let colorKey, let oldSize, let newSize,
                     let oldCenter, let newCenter):
            if let obj = objects[colorKey] as? RectResizable {
                obj.setSize(width: oldSize.width, height: oldSize.height)
                // 中心也要回去：手柄调整同时改了尺寸与位置（锚点模型）。
                // 相对**当前**中心写，与 mouseDragged 的写法保持一致。
                obj.move(by: CGVector(dx: oldCenter.x - obj.center.x,
                                      dy: oldCenter.y - obj.center.y))
                updateAttachedArrows(forParent: colorKey)
                redoStack.append(.resize(colorKey: colorKey, oldSize: oldSize, newSize: newSize,
                                         oldCenter: oldCenter, newCenter: newCenter))
            }

        case .editText(let colorKey, let previous):
            if let shape = objects[colorKey] as? TextShape {
                let current = shape.text
                shape.text = previous
                updateAttachedArrows(forParent: colorKey)
                redoStack.append(.editText(colorKey: colorKey, previous: current))
            }

        case .restyle(let colorKey, let oldColor, let newColor, let oldLineWidth, let newLineWidth):
            if let obj = objects[colorKey] {
                obj.color = oldColor
                if let width = oldLineWidth { AnnotationView.setLineWidth(width, on: obj) }
                // redo 记录必须**原样沿用传进来的 newColor / newLineWidth**。
                // 不能在改回旧值之后再读 `obj.color` / `lineWidth(of:)` —— 那时读到的
                // 已经是旧值，重做记录里的新旧值相等，重做就成了空操作
                // （实测：换色后撤销再重做，颜色与线宽都回不去）。
                redoStack.append(.restyle(colorKey: colorKey,
                                          oldColor: oldColor, newColor: newColor,
                                          oldLineWidth: oldLineWidth,
                                          newLineWidth: newLineWidth))
            }
        }

        hitTestBuffer.redrawAll(objects: objects, zOrder: zOrder)
        renumberStepBadges()
        refreshDebugView()
        needsDisplay = true
        onContentSnapshotChanged?()
    }

    func performRedo() {
        guard let action = redoStack.popLast() else { return }
        selectedKey = nil

        switch action {
        case .add(let added, let zOrderBefore, let zOrderAfter):
            for (key, obj) in added {
                objects[key] = obj
            }
            zOrder = zOrderAfter
            undoStack.append(.add(objects: added,
                                  zOrderBefore: zOrderBefore,
                                  zOrderAfter: zOrderAfter))

        case .delete(let deleted, let zOrderBefore, let zOrderAfter):
            for (key, _) in deleted {
                objects.removeValue(forKey: key)
            }
            zOrder = zOrderAfter
            undoStack.append(.delete(objects: deleted,
                                     zOrderBefore: zOrderBefore,
                                     zOrderAfter: zOrderAfter))

        case .move(let colorKey, let delta, let detached):
            if let obj = objects[colorKey] {
                obj.move(by: delta)
                // 重做这次移动 = 再次解除附着（与当初拖拽的效果保持一致）
                if detached != nil, let arrow = obj as? Arrow {
                    arrow.startAttachment = nil
                    arrow.endAttachment = nil
                }
                updateAttachedArrows(forParent: colorKey)
                undoStack.append(.move(colorKey: colorKey, delta: delta, detached: detached))
            }

        case .rotate(let colorKey, let angle, let detached):
            if let obj = objects[colorKey] {
                obj.rotate(by: angle)
                if detached != nil, let arrow = obj as? Arrow {
                    arrow.startAttachment = nil
                    arrow.endAttachment = nil
                }
                updateAttachedArrows(forParent: colorKey)
                undoStack.append(.rotate(colorKey: colorKey, angle: angle, detached: detached))
            }

        case .scale(let colorKey, let factor, let detached):
            if let obj = objects[colorKey] {
                obj.scale(by: factor)
                if detached != nil, let arrow = obj as? Arrow {
                    arrow.startAttachment = nil
                    arrow.endAttachment = nil
                }
                updateAttachedArrows(forParent: colorKey)
                undoStack.append(.scale(colorKey: colorKey, factor: factor, detached: detached))
            }

        case .resize(let colorKey, let oldSize, let newSize,
                     let oldCenter, let newCenter):
            if let obj = objects[colorKey] as? RectResizable {
                obj.setSize(width: newSize.width, height: newSize.height)
                // 中心同样要重做回去（与 undo 对称）
                obj.move(by: CGVector(dx: newCenter.x - obj.center.x,
                                      dy: newCenter.y - obj.center.y))
                updateAttachedArrows(forParent: colorKey)
                undoStack.append(.resize(colorKey: colorKey, oldSize: oldSize, newSize: newSize,
                                         oldCenter: oldCenter, newCenter: newCenter))
            }

        case .editText(let colorKey, let previous):
            if let shape = objects[colorKey] as? TextShape {
                let current = shape.text
                shape.text = previous
                updateAttachedArrows(forParent: colorKey)
                undoStack.append(.editText(colorKey: colorKey, previous: current))
            }

        case .restyle(let colorKey, let oldColor, let newColor, let oldLineWidth, let newLineWidth):
            if let obj = objects[colorKey] {
                obj.color = newColor
                if let width = newLineWidth { AnnotationView.setLineWidth(width, on: obj) }
                undoStack.append(.restyle(colorKey: colorKey,
                                          oldColor: oldColor, newColor: newColor,
                                          oldLineWidth: oldLineWidth,
                                          newLineWidth: newLineWidth))
            }
        }

        hitTestBuffer.redrawAll(objects: objects, zOrder: zOrder)
        renumberStepBadges()
        refreshDebugView()
        needsDisplay = true
        onContentSnapshotChanged?()
    }
}
