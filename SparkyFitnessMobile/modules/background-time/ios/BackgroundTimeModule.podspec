Pod::Spec.new do |s|
  s.name           = 'BackgroundTimeModule'
  s.version        = '1.0.0'
  s.summary        = 'Asks iOS for a little more time after the app leaves the screen.'
  s.author         = 'SparkyFitness'
  s.homepage       = 'https://github.com/CodeWithCJ/SparkyFitness'
  s.platforms      = { :ios => '15.1' }
  s.source         = { git: '' }
  s.static_framework = true
  s.license        = 'MIT'

  s.dependency 'ExpoModulesCore'

  s.source_files = '**/*.{h,m,mm,swift,hpp,cpp}'
end
