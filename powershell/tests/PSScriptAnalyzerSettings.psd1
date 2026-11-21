@{
    # Test code is linted too, but rules that only make sense for shipped code are relaxed:
    # stubs keep Windows parameter names they never use, fixtures use literal host names.
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        'PSReviewUnusedParameter'
        'PSAvoidUsingComputerNameHardcoded'
        'PSUseShouldProcessForStateChangingFunctions'
    )
}
