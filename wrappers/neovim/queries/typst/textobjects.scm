;; extends

(let
  pattern: (call)
  value: (_) @function.inside) @function.around

(lambda
  value: (_) @function.inside) @function.around

[
  (call
    (group
      ((_) @parameter.inside @parameter.around . ","? @parameter.around)))
  (lambda
    pattern: (group
      ((_) @parameter.inside @parameter.around . ","? @parameter.around)))
]

(comment) @comment.inside
(comment)+ @comment.around
