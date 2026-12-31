package lox

import "core:fmt"

Scope_Info :: struct {
    // @Performance: Maybe a set here?
    defined_variables: [dynamic]string,
    defined_functions: [dynamic]string,
    defined_classes: [dynamic]string,

    is_function_scope: bool,
}

delete_scope_info :: proc(info: Scope_Info) {
    delete(info.defined_variables)
    delete(info.defined_functions)
    delete(info.defined_classes)
}

Analyzer :: struct {
    file: ^Lox_File,
    scope_infos: [dynamic]Scope_Info,

    currently_defining: string,
}

delete_analyzer :: proc(analyzer: ^Analyzer) {
    for info in analyzer.scope_infos {
        delete_scope_info(info)
    }

    delete(analyzer.scope_infos)
}

get_current_scope_info :: proc(analyzer: ^Analyzer) -> ^Scope_Info {
    return &analyzer.scope_infos[len(analyzer.scope_infos) - 1]
}

add_scope_info :: proc(analyzer: ^Analyzer, is_function_scope: bool) {
    resize(&analyzer.scope_infos, len(analyzer.scope_infos) + 1)
    info := get_current_scope_info(analyzer)
    info.is_function_scope = is_function_scope
}

remove_scope_info :: proc(analyzer: ^Analyzer) {
    scope_info := pop(&analyzer.scope_infos)
    delete_scope_info(scope_info)
}

add_function_definition :: proc(analyzer: ^Analyzer, name: string) {
    info := get_current_scope_info(analyzer)
    append(&info.defined_functions, name)
}

add_variable_definition :: proc(analyzer: ^Analyzer, name: string) {
    info := get_current_scope_info(analyzer)
    append(&info.defined_variables, name)
}

add_class_definition :: proc(analyzer: ^Analyzer, name: string) {
    info := get_current_scope_info(analyzer)
    append(&info.defined_classes, name)
}

analyze :: proc(analyzer: ^Analyzer, ast: ^Ast) {
    switch ast.type {
    case .Scope:
        ast_scope := cast(^Ast_Scope)ast

        add_scope_info(analyzer, false)
        defer remove_scope_info(analyzer)

        for child in ast_scope.children {
            analyze(analyzer, child)
        }

    case .Function:
        ast_function := cast(^Ast_Function)ast

        info := get_current_scope_info(analyzer)
        for def in info.defined_functions {
            if def == ast_function.name {
                    report_error(analyzer.file, ast.span, "Cannot redefine a function '%v' in the same scope as a previous definition with the same name.", ast_function.name)
            }
        }

        for def in info.defined_classes {
            if def == ast_function.name {
                    report_error(analyzer.file, ast.span, "Cannot define a function '%v' in the same scope as a class definition with the same name.", ast_function.name)
            }
        }

        for def in info.defined_variables {
            if def == ast_function.name {
                report_error(analyzer.file, ast.span, "Cannot define a function '%v' in the same scope as a variable definition with the same name.", ast_function.name)
            }
        }

        add_function_definition(analyzer, ast_function.name)

        add_scope_info(analyzer, true)
        defer remove_scope_info(analyzer)

        // Treat function parameters as declarations.
        for param in ast_function.params {
            add_variable_definition(analyzer, param)
        }

        for child in ast_function.body.children {
            analyze(analyzer, child)
        }

    case .Class:
        // @Incomplete: I don't think classes can be closures... Maybe we need to enforce that here.
        ast_class := cast(^Ast_Class)ast

        info := get_current_scope_info(analyzer)
        for def in info.defined_functions {
            if def == ast_class.name {
                    report_error(analyzer.file, ast.span, "Cannot define a class '%v' in the same scope as a function definition with the same name.", ast_class.name)
            }
        }

        for def in info.defined_classes {
            if def == ast_class.name {
                    report_error(analyzer.file, ast.span, "Cannot redefine a class '%v' in the same scope as a previous definition with the same name.", ast_class.name)
            }
        }

        for def in info.defined_variables {
            if def == ast_class.name {
                report_error(analyzer.file, ast.span, "Cannot define a class '%v' in the same scope as a variable definition with the same name.", ast_class.name)
            }
        }

        add_class_definition(analyzer, ast_class.name)

        add_scope_info(analyzer, false)
        defer remove_scope_info(analyzer)

        for child in ast_class.body.children {
            if child.type != .VarDefinition && child.type != .Class && child.type != .Function {
                report_error(analyzer.file, child.span, "Class bodies can only contain class definitions, function definitions or variable definitions.")
            }
            analyze(analyzer, child)
        }

    case .VarDefinition:
        ast_vardef := cast(^Ast_Var_Definition)ast

        analyzer.currently_defining = ast_vardef.name
        analyze(analyzer, ast_vardef.value)
        analyzer.currently_defining = ""

        info := get_current_scope_info(analyzer)
        for def in info.defined_functions {
            if def == ast_vardef.name {
                    report_error(analyzer.file, ast.span, "Cannot define a variable '%v' in the same scope as a function definition with the same name.", ast_vardef.name)
            }
        }

        for def in info.defined_classes {
            if def == ast_vardef.name {
                    report_error(analyzer.file, ast.span, "Cannot define a variable '%v' in the same scope as a class definition with the same name.", ast_vardef.name)
            }
        }

        if len(analyzer.scope_infos) > 1 {
            // We are not in global scope, so redefinition is an error.
            for def in info.defined_variables {
                if def == ast_vardef.name {
                    report_error(analyzer.file, ast.span, "Cannot redefine a variable '%v' in a scope that is not the global scope.", ast_vardef.name)
                }
            }
        }

        add_variable_definition(analyzer, ast_vardef.name)

    case .Print:
        ast_print := cast(^Ast_Print)ast

        analyze(analyzer, ast_print.expr)

    case .Var:
        ast_var := cast(^Ast_Var)ast

        // If we are using a variable in its own initializer and it's not in global scope,
        // then error.
        if len(analyzer.scope_infos) > 1 && analyzer.currently_defining == ast_var.name {
                report_error(analyzer.file, ast.span, "Cannot use a local variable in its own initializer.")
        }

        // Resolve native procedures.
        if ast_var.name == "clock" {
            break
        }

        hops, found := resolve(analyzer, ast_var.name)
        if !found {
            report_error(analyzer.file, ast.span, "Variable '%v' was used, but it hasn't been defined yet.", ast_var.name)
        }

        ast_var.hops_to_resolve = hops

    case .Call:
        ast_call := cast(^Ast_Call)ast

        analyze(analyzer, ast_call.identifier_expr)
        for arg in ast_call.args {
            analyze(analyzer, arg)
        }

    case .Negate: fallthrough
    case .Not:
        ast_op := cast(^Ast_Unary_Operator)ast

        analyze(analyzer, ast_op.operand)

    case .And: fallthrough
    case .Or: fallthrough
    case .Plus: fallthrough
    case .Minus: fallthrough
    case .Times: fallthrough
    case .Divide: fallthrough
    case .NotEqual: fallthrough
    case .Equal: fallthrough
    case .Less: fallthrough
    case .LessEqual: fallthrough
    case .Greater: fallthrough
    case .GreaterEqual:
        ast_op := cast(^Ast_Binary_Operator)ast

        analyze(analyzer, ast_op.left)
        analyze(analyzer, ast_op.right)

    case .Number: // Ignore
    case .Bool:   // Ignore
    case .String: // Ignore
    case .Nil:    // Ignore
    case .This:   // Ignore

    case .If:
        ast_if := cast(^Ast_If)ast

        analyze(analyzer, ast_if.condition)
        analyze(analyzer, ast_if.if_true)
        if ast_if.if_false != nil {
            analyze(analyzer, ast_if.if_false)
        }

    case .While:
        ast_while := cast(^Ast_While)ast

        analyze(analyzer, ast_while.condition)
        analyze(analyzer, ast_while.body)

    case .For:
        ast_for := cast(^Ast_For)ast

        add_scope_info(analyzer, false)
        defer remove_scope_info(analyzer)

        if ast_for.initializer != nil {
            analyze(analyzer, ast_for.initializer)
        }
        if ast_for.condition != nil {
            analyze(analyzer, ast_for.condition)
        }
        if ast_for.incrementer != nil {
            analyze(analyzer, ast_for.incrementer)
        }
        analyze(analyzer, ast_for.body)

    case .Return:
        ast_return := cast(^Ast_Return)ast

        // If we aren't in a function, then this is an error.
        in_function := false
        #reverse for info in analyzer.scope_infos {
            if info.is_function_scope {
                in_function = true
                break
            }
        }
        if !in_function {
            report_error(analyzer.file, ast.span, "Return can only be used inside the body of a function.")
        }

        if ast_return.expr != nil {
            analyze(analyzer, ast_return.expr)
        }

    case .Assign:
        ast_assign := cast(^Ast_Assign)ast

        analyze(analyzer, ast_assign.left)

        #partial switch ast_assign.left.type {
        case .Var:
            left := cast(^Ast_Var)ast_assign.left

            // If we are assigning to a variable that isn't defined, then that's an error.
            var_is_defined := false
            lookup: #reverse for info in analyzer.scope_infos {
                for def in info.defined_functions {
                    if def == left.name {
                        report_error(analyzer.file, ast.span, "Attempt to assign to a function definition '%v'.", left.name)
                    }
                }

                for def in info.defined_classes {
                    if def == left.name {
                        report_error(analyzer.file, ast.span, "Attempt to assign to a class definition '%v'.", left.name)
                    }
                }

                for def in info.defined_variables {
                    if def == left.name {
                        var_is_defined = true
                        break lookup
                    }
                }
            }

            if !var_is_defined {
                report_error(analyzer.file, ast.span, "Attempt to assign to variable '%v', but it wasn't declared yet.", left.name)
            }

        case .PropertyAccess: // Do nothing. @Incomplete: Once we add a type system, these semantics will change.

        case:
            report_error(analyzer.file, ast.span, "Attempt to assign to a non-assignable expression. Only identifiers are assignable.")
        }

        analyze(analyzer, ast_assign.right)

    case .PropertyAccess:
        ast_access := cast(^Ast_Property_Access)ast

        analyze(analyzer, ast_access.left)
        // @Incomplete: Ideally we'd verify that the property exists on the object we're accessing.
        // In the usual definition of Lox, you can assign to non-existant properties. I think that's just a bad idea in general.
    }
}

resolve :: proc(analyzer: ^Analyzer, name: string) -> (hops: int, found: bool) {
    #reverse for info in analyzer.scope_infos {
        for def in info.defined_variables {
            if def == name {
                return hops, true
            }
        }

        for def in info.defined_functions {
            if def == name {
                return hops, true
            }
        }

        for def in info.defined_classes {
            if def == name {
                return hops, true
            }
        }

        hops += 1
    }

    return 0, false
}
